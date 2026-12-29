package core

import (
	"bytes"
	"container/list"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverMemoryBytes = 32 << 20
const nativeCoverMemoryEntries = 128
const nativeCoverTTL = 30 * 24 * time.Hour

type nativeCoverEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
}

type nativeCoverVictim struct {
	key   string
	entry nativeCoverEntry
}

type nativeCoverCall struct {
	done      chan struct{}
	path      string
	err       error
	waiters   int
	cancel    context.CancelFunc
	cancelled bool
}

type nativeMemoryCover struct {
	data []byte
	node *list.Element
}

type nativeMemoryCoverCall struct {
	done      chan struct{}
	data      []byte
	err       error
	waiters   int
	cancel    context.CancelFunc
	cancelled bool
}

type nativeCoverCache struct {
	directory      string
	downloader     *Downloader
	mu             sync.Mutex
	diskMu         sync.Mutex
	entries        map[string]nativeCoverEntry
	diskLRU        list.List
	diskNodes      map[string]*list.Element
	memoryLRU      list.List
	pruneSequence  uint64
	pending        map[string]*nativeCoverCall
	memory         map[string]nativeMemoryCover
	memoryPending  map[string]*nativeMemoryCoverCall
	memorySize     int64
	slots          chan struct{}
	repairSlots    chan struct{}
	repairs        map[string]*nativeCoverRepair
	size           int64
	limit          int64
	writeCacheFile func(string, []byte) error
	writing        *nativeCoverCall
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	cache := &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, diskNodes: map[string]*list.Element{}, pending: map[string]*nativeCoverCall{},
		memory: map[string]nativeMemoryCover{}, memoryPending: map[string]*nativeMemoryCoverCall{},
		slots: make(chan struct{}, 6), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 1), repairs: map[string]*nativeCoverRepair{},
	}
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		if (strings.HasPrefix(file.Name(), ".decode-") || strings.HasPrefix(file.Name(), ".prune-")) && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		cache.entries[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		cache.size += info.Size()
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	for _, key := range keys {
		cache.touchDiskLocked(key)
	}
	cache.removePruned(cache.detachPruned(cache.pruneLocked("")))
	return cache
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	return downloader.providerBaseURL(source) + "/"
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".img")
	fallback := ""
	cache.mu.Lock()
	for {
		entry, found := cache.entries[key]
		if !found {
			break
		}
		cache.mu.Unlock()
		info, err := os.Stat(path)
		cache.mu.Lock()
		if cache.entries[key] != entry {
			continue
		}
		if err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			cache.touchDiskLocked(key)
			age := time.Since(entry.updatedAt)
			if !force && age >= 0 && age < nativeCoverTTL {
				cache.mu.Unlock()
				return path, nil
			}
			if !force {
				fallback = path
			}
		} else if cache.writing == nil || cache.pending[key] != cache.writing {
			cache.forgetDiskLocked(key)
		}
		break
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", errors.New("海报正在加载，请稍后重试")
		}
		work, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
		call = &nativeCoverCall{done: make(chan struct{}), waiters: 1, cancel: cancel}
		cache.pending[key] = call
		go cache.fetch(key, drama, referer, fallback, call, work)
	} else {
		call.waiters++
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		cache.releaseCoverWaiter(key, call)
		return "", ctx.Err()
	case <-call.done:
		return call.path, call.err
	}
}

func (cache *nativeCoverCache) releaseCoverWaiter(key string, call *nativeCoverCall) {
	cache.mu.Lock()
	if cache.pending[key] != call {
		cache.mu.Unlock()
		return
	}
	call.waiters--
	var cancel context.CancelFunc
	if call.waiters == 0 {
		delete(cache.pending, key)
		cancel = call.cancel
	}
	cache.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (cache *nativeCoverCache) fetch(key string, drama LibraryDrama, referer, fallback string, call *nativeCoverCall, ctx context.Context) {
	defer call.cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		source := canonicalProviderSource(drama.Source)
		if source == "" {
			source = SourceFromDramaID(drama.ID)
		}
		data, err = cache.download(ctx, source, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	if err == nil && ctx.Err() != nil {
		err = ctx.Err()
	}
	path := filepath.Join(cache.directory, key+".img")
	cache.diskMu.Lock()
	cache.mu.Lock()
	if err == nil {
		if cache.pending[key] != call || ctx.Err() != nil {
			err = context.Canceled
		} else {
			cache.writing = call
		}
	}
	cache.mu.Unlock()
	if err == nil {
		writer := cache.writeCacheFile
		if writer == nil {
			writer = writeNativeCacheFileWithoutSync
		}
		err = writer(path, data)
	}
	fallbackExists := false
	if err != nil && fallback != "" && ctx.Err() == nil {
		_, statErr := os.Stat(fallback)
		fallbackExists = statErr == nil
	}
	cache.mu.Lock()
	cache.writing = nil
	var pruned []nativeCoverVictim
	switch {
	case call.cancelled:
		if err == nil {
			cache.mu.Unlock()
			removeErr := os.Remove(path)
			cache.mu.Lock()
			if removeErr == nil || os.IsNotExist(removeErr) {
				cache.forgetDiskLocked(key)
			} else {
				cache.recordDiskEntryLocked(key, int64(len(data)))
			}
		}
		err = context.Canceled
	case err == nil:
		cache.recordDiskEntryLocked(key, int64(len(data)))
		pruned = cache.pruneLocked(key)
		call.path = path
	case fallbackExists && ctx.Err() == nil && cache.pending[key] == call:
		call.path, err = fallback, nil
	}
	call.err = err
	if cache.pending[key] == call {
		delete(cache.pending, key)
	}
	close(call.done)
	cache.mu.Unlock()
	detached := cache.detachPruned(pruned)
	cache.diskMu.Unlock()
	cache.removePruned(detached)
	if err != nil {
		cache.downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", Source: drama.Source, DramaID: drama.ID, Message: err.Error()})
	}
}

func (cache *nativeCoverCache) recordDiskEntryLocked(key string, size int64) {
	now := time.Now()
	cache.size += size - cache.entries[key].size
	cache.entries[key] = nativeCoverEntry{size: size, updatedAt: now, usedAt: now}
	cache.touchDiskLocked(key)
}

func (cache *nativeCoverCache) touchDiskLocked(key string) {
	if node := cache.diskNodes[key]; node != nil {
		cache.diskLRU.MoveToFront(node)
		return
	}
	cache.diskNodes[key] = cache.diskLRU.PushFront(key)
}

func (cache *nativeCoverCache) forgetDiskLocked(key string) {
	cache.size -= cache.entries[key].size
	delete(cache.entries, key)
	if node := cache.diskNodes[key]; node != nil {
		cache.diskLRU.Remove(node)
		delete(cache.diskNodes, key)
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, source, address, referer string) ([]byte, error) {
	request, err := http.NewRequestWithContext(context.WithValue(ctx, nativeCoverNetworkKey{}, true), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	request.Header.Set("Sec-Fetch-Mode", "no-cors")
	request.Header.Set("Sec-Fetch-Dest", "image")
	client := *cache.downloader.clientForContext(request.Context())
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		request.Header.Set("Referer", referer)
		return nil
	}
	response, err := client.Do(request)
	if err != nil {
		closeIdleOnTimeout(ctx, &client, err)
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("海报请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		closeIdleOnTimeout(ctx, &client, err)
		return nil, err
	}
	if len(data) > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	if nativeIsCoverImage(data) {
		return data, nil
	}
	decrypts, decryptErr := cache.coverDecryptRules(ctx, source, address)
	data = nativeDecodeCoverWith(data, decrypts)
	if !nativeIsCoverImage(data) {
		if decryptErr != nil {
			return nil, decryptErr
		}
		return nil, errors.New("站源未返回有效海报")
	}
	return data, nil
}

func (cache *nativeCoverCache) coverDecryptRules(ctx context.Context, source, address string) ([]CoverDecrypt, error) {
	if cache.downloader == nil || source == "" {
		return nil, nil
	}
	provider, ok := cache.downloader.provider(source)
	if !ok {
		return nil, nil
	}
	decryptor, ok := providerAs[CoverDecryptProvider](provider)
	if !ok {
		return nil, nil
	}
	return decryptor.CoverDecrypt(ctx, address)
}

func nativeDecodeCover(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		block, err := aes.NewCipher([]byte("f5d965df75336270"))
		if err == nil {
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
	}
	plain := append([]byte(nil), data...)
	key := []byte("2019ysapp7527")
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	if image, ok := nativeDecodeSingleByteXORCover(data); ok {
		return image
	}
	return data
}

func nativeDecodeSingleByteXORCover(data []byte) ([]byte, bool) {
	if len(data) <= 16 {
		return nil, false
	}
	key := data[0]
	payload := data[1:]
	var header [256]byte
	probeLen := min(len(header), len(payload))
	for index := 0; index < probeLen; index++ {
		header[index] = payload[index] ^ key
	}
	if !nativeIsCoverImage(header[:probeLen]) {
		return nil, false
	}
	plain := make([]byte, len(payload))
	copy(plain, header[:probeLen])
	for index := probeLen; index < len(payload); index++ {
		plain[index] = payload[index] ^ key
	}
	return plain, true
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

func (cache *nativeCoverCache) pruneLocked(keep string) []nativeCoverVictim {
	var victims []nativeCoverVictim
	for cache.size > cache.limit || len(cache.entries) > nativeCoverCacheEntries {
		node := cache.diskLRU.Back()
		if node != nil && node.Value.(string) == keep {
			node = node.Prev()
		}
		if node == nil {
			break
		}
		key := node.Value.(string)
		victims = append(victims, nativeCoverVictim{key: key, entry: cache.entries[key]})
		cache.forgetDiskLocked(key)
	}
	return victims
}

func (cache *nativeCoverCache) detachPruned(victims []nativeCoverVictim) []string {
	var detached []string
	for _, victim := range victims {
		path := filepath.Join(cache.directory, victim.key+".img")
		cache.pruneSequence++
		target := filepath.Join(cache.directory, fmt.Sprintf(".prune-%d-%s", cache.pruneSequence, victim.key))
		info, err := os.Lstat(path)
		if err == nil && !info.Mode().IsRegular() {
			err = errors.New("not a regular cover file")
		}
		if err == nil {
			err = os.Rename(path, target)
		}
		if err == nil {
			detached = append(detached, target)
		} else if !os.IsNotExist(err) {
			cache.mu.Lock()
			cache.entries[victim.key] = victim.entry
			cache.size += victim.entry.size
			cache.diskNodes[victim.key] = cache.diskLRU.PushBack(victim.key)
			cache.mu.Unlock()
		}
	}
	return detached
}

func (cache *nativeCoverCache) removePruned(paths []string) {
	for _, path := range paths {
		_ = os.Remove(path)
	}
}

func (cache *nativeCoverCache) cancelPending() {
	cache.mu.Lock()
	cancels := cache.cancelPendingLocked()
	cache.mu.Unlock()
	for _, cancel := range cancels {
		cancel()
	}
}

func (cache *nativeCoverCache) cancelPendingLocked() []context.CancelFunc {
	cancels := make([]context.CancelFunc, 0, len(cache.pending)+len(cache.memoryPending))
	for key, call := range cache.pending {
		delete(cache.pending, key)
		call.cancelled = true
		cancels = append(cancels, call.cancel)
	}
	if call := cache.writing; call != nil && !call.cancelled {
		call.cancelled = true
		cancels = append(cancels, call.cancel)
	}
	for key, call := range cache.memoryPending {
		delete(cache.memoryPending, key)
		call.cancelled = true
		cancels = append(cancels, call.cancel)
	}
	return cancels
}

func (cache *nativeCoverCache) clearMemory() {
	cache.mu.Lock()
	clear(cache.memory)
	cache.memoryLRU.Init()
	cache.memorySize = 0
	cancels := make([]context.CancelFunc, 0, len(cache.memoryPending))
	for key, call := range cache.memoryPending {
		delete(cache.memoryPending, key)
		call.cancelled = true
		cancels = append(cancels, call.cancel)
	}
	cache.mu.Unlock()
	for _, cancel := range cancels {
		cancel()
	}
}

func (cache *nativeCoverCache) loadAddressMemory(ctx context.Context, drama LibraryDrama, force bool) ([]byte, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return nil, errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	cache.mu.Lock()
	if !force {
		if entry, found := cache.memory[key]; found {
			cache.memoryLRU.MoveToFront(entry.node)
			cache.mu.Unlock()
			return entry.data, nil
		}
	}
	call := cache.memoryPending[key]
	if call == nil {
		if len(cache.memoryPending) >= 256 {
			cache.mu.Unlock()
			return nil, errors.New("海报正在加载，请稍后重试")
		}
		work, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
		call = &nativeMemoryCoverCall{done: make(chan struct{}), waiters: 1, cancel: cancel}
		cache.memoryPending[key] = call
		go cache.fetchMemory(key, drama, referer, call, work)
	} else {
		call.waiters++
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		cache.releaseMemoryCoverWaiter(key, call)
		return nil, ctx.Err()
	case <-call.done:
		return call.data, call.err
	}
}

func (cache *nativeCoverCache) releaseMemoryCoverWaiter(key string, call *nativeMemoryCoverCall) {
	cache.mu.Lock()
	if cache.memoryPending[key] != call {
		cache.mu.Unlock()
		return
	}
	call.waiters--
	var cancel context.CancelFunc
	if call.waiters == 0 {
		delete(cache.memoryPending, key)
		cancel = call.cancel
	}
	cache.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (cache *nativeCoverCache) fetchMemory(key string, drama LibraryDrama, referer string, call *nativeMemoryCoverCall, ctx context.Context) {
	defer call.cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		source := canonicalProviderSource(drama.Source)
		if source == "" {
			source = SourceFromDramaID(drama.ID)
		}
		data, err = cache.download(ctx, source, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	if err == nil && ctx.Err() != nil {
		err = ctx.Err()
	}
	cache.mu.Lock()
	if call.cancelled || cache.memoryPending[key] != call {
		err = context.Canceled
	}
	if err == nil && int64(len(data)) <= nativeCoverMemoryBytes {
		if old, ok := cache.memory[key]; ok {
			cache.memorySize -= int64(len(old.data))
			cache.memoryLRU.Remove(old.node)
		}
		cache.memory[key] = nativeMemoryCover{data: data, node: cache.memoryLRU.PushFront(key)}
		cache.memorySize += int64(len(data))
		cache.pruneMemory(key)
	}
	if err == nil {
		call.data = data
	}
	call.err = err
	if cache.memoryPending[key] == call {
		delete(cache.memoryPending, key)
	}
	close(call.done)
	cache.mu.Unlock()
}

func (cache *nativeCoverCache) pruneMemory(keep string) {
	for cache.memorySize > nativeCoverMemoryBytes || len(cache.memory) > nativeCoverMemoryEntries {
		node := cache.memoryLRU.Back()
		if node != nil && node.Value.(string) == keep {
			node = node.Prev()
		}
		if node == nil {
			break
		}
		key := node.Value.(string)
		cache.memorySize -= int64(len(cache.memory[key].data))
		delete(cache.memory, key)
		cache.memoryLRU.Remove(node)
	}
}
