package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type nativeDownloadAsset struct {
	address string
	name    string
	data    []byte
	key     bool
}

type nativeDownloadBundle struct {
	assets    []nativeDownloadAsset
	playlists map[string][]byte
	quality   int
}

type nativeDownloadFileState struct {
	URL       string `json:"url"`
	Validator string `json:"validator"`
	Total     int64  `json:"total"`
	Complete  bool   `json:"complete"`
}

var nativeDownloadVolatileQueryKeys = map[string]struct{}{
	"token": {}, "sign": {}, "sig": {}, "expires": {}, "exp": {},
	"auth": {}, "auth_key": {}, "key": {}, "timestamp": {}, "ts": {},
	"t": {}, "e": {}, "hdnts": {}, "policy": {}, "signature": {},
}

func nativeDownloadVolatileQueryKey(key string) bool {
	key = strings.ToLower(strings.TrimSpace(key))
	if _, found := nativeDownloadVolatileQueryKeys[key]; found {
		return true
	}
	return strings.HasPrefix(key, "x-amz-") || strings.HasPrefix(key, "x-oss-")
}

func nativeDownloadStableQuery(raw string) string {
	values, err := url.ParseQuery(raw)
	if err != nil {
		return raw
	}
	for key := range values {
		if nativeDownloadVolatileQueryKey(key) {
			delete(values, key)
			continue
		}
		sort.Strings(values[key])
	}
	return values.Encode()
}

func nativeDownloadStableURL(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return address
	}
	parsed.RawQuery = nativeDownloadStableQuery(parsed.RawQuery)
	parsed.ForceQuery = parsed.RawQuery != ""
	parsed.Fragment = ""
	return parsed.String()
}

func nativeDownloadBundleFingerprint(entry string, media ProviderMedia, bundle nativeDownloadBundle) string {
	identity := entry + "\x00" + nativeDownloadStableURL(media.URL) + "\x00" + hex.EncodeToString(media.CENCKey) + "\x00" + strconv.Itoa(bundle.quality)
	for _, asset := range bundle.assets {
		identity += "\x00" + asset.name + "\x00" + strconv.FormatBool(asset.key) + "\x00" + string(asset.data)
	}
	encoded, _ := json.Marshal(bundle.playlists)
	identity += "\x00" + string(encoded)
	fingerprint := sha256.Sum256([]byte(identity))
	return hex.EncodeToString(fingerprint[:])
}

type nativeDownloadLegacyAsset struct {
	metadataPath string
	metadata     nativeDownloadFileState
}

func nativeDownloadScanLegacyAssets(directory string) map[string][]nativeDownloadLegacyAsset {
	assets := map[string][]nativeDownloadLegacyAsset{}
	metadataFiles, _ := filepath.Glob(filepath.Join(directory, "*.json"))
	for _, metadataPath := range metadataFiles {
		data, err := os.ReadFile(metadataPath)
		if err != nil {
			continue
		}
		var metadata nativeDownloadFileState
		if json.Unmarshal(data, &metadata) != nil || metadata.URL == "" {
			continue
		}
		key := nativeDownloadStableURL(metadata.URL)
		assets[key] = append(assets[key], nativeDownloadLegacyAsset{
			metadataPath: metadataPath,
			metadata:     metadata,
		})
	}
	return assets
}

func nativeDownloadMigrateAsset(target, address string, legacy map[string][]nativeDownloadLegacyAsset) {
	key := nativeDownloadStableURL(address)
	items, found := legacy[key]
	if !found {
		return
	}
	itemIndex := -1
	for index, candidate := range items {
		if _, err := os.Stat(candidate.metadataPath); err == nil {
			itemIndex = index
			break
		}
	}
	if itemIndex < 0 {
		return
	}
	item := items[itemIndex]
	previous := strings.TrimSuffix(item.metadataPath, ".json")
	for _, suffix := range []string{"", ".part"} {
		oldPath, newPath := previous+suffix, target+suffix
		if oldPath == newPath {
			continue
		}
		if _, err := os.Stat(newPath); err == nil {
			continue
		}
		if _, err := os.Stat(oldPath); err == nil {
			_ = os.Rename(oldPath, newPath)
		}
	}
	if item.metadata.URL != address {
		item.metadata.URL = address
		encoded, _ := json.Marshal(item.metadata)
		_ = nativeDownloadWrite(target+".json", encoded)
		if item.metadataPath != target+".json" {
			_ = os.Remove(item.metadataPath)
		}
	}
	items = append(items[:itemIndex], items[itemIndex+1:]...)
	if len(items) == 0 {
		delete(legacy, key)
	} else {
		legacy[key] = items
	}
}

func (manager *nativeDownloads) transferMedia(ctx context.Context, job nativeDownloadJob, media ProviderMedia) (nativeDownloadResult, error) {
	ctx = providerMediaContext(ctx, media.Credentials)
	bundle := nativeDownloadBundle{quality: media.Quality, playlists: map[string][]byte{}}
	parsed, err := url.Parse(media.URL)
	if err != nil || !IsProviderHTTPMediaURL(media.URL) {
		return nativeDownloadResult{}, errors.New("下载地址无效")
	}
	hls := media.Playlist != "" || strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8")
	entry := "media.mp4"
	if hls {
		bundle, err = manager.downloadBundle(ctx, media, job.Quality)
		if err != nil {
			return nativeDownloadResult{}, err
		}
		entry = "index.m3u8"
	} else {
		bundle.assets = []nativeDownloadAsset{{address: media.URL, name: entry}}
	}
	directory := manager.jobDirectory(job)
	fingerprint := nativeDownloadBundleFingerprint(entry, media, bundle)
	marker := filepath.Join(directory, ".bundle")
	previous, _ := os.ReadFile(marker)
	var legacyAssets map[string][]nativeDownloadLegacyAsset
	if len(previous) > 0 && string(previous) != "v2:"+fingerprint {
		legacy := len(previous) == 64
		if legacy {
			_, err := hex.DecodeString(string(previous))
			if err != nil {
				legacy = false
			}
		}
		if legacy {
			legacyAssets = nativeDownloadScanLegacyAssets(directory)
		} else if err := os.RemoveAll(directory); err != nil {
			return nativeDownloadResult{}, errors.New("无法替换旧的下载文件")
		}
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nativeDownloadResult{}, errors.New("无法创建下载文件，请检查存储空间")
	}
	if err := nativeDownloadWrite(marker, []byte("v2:"+fingerprint)); err != nil {
		return nativeDownloadResult{}, err
	}
	if legacyAssets != nil {
		for _, asset := range bundle.assets {
			nativeDownloadMigrateAsset(filepath.Join(directory, asset.name), asset.address, legacyAssets)
		}
	}
	workCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	queue := make(chan int)
	var group sync.WaitGroup
	var stateMu sync.Mutex
	var failure error
	received := make([]int64, len(bundle.assets))
	fractions := make([]float64, len(bundle.assets))
	var completedBytes int64
	var aggregateFraction float64
	report := func(index int, bytes, total int64, complete bool) {
		stateMu.Lock()
		defer stateMu.Unlock()
		if bytes > received[index] {
			completedBytes += bytes - received[index]
			received[index] = bytes
		}
		fraction := 0.0
		if total > 0 {
			fraction = min(1, float64(bytes)/float64(total))
		}
		if complete {
			fraction = 1
		}
		if fraction > fractions[index] {
			aggregateFraction += fraction - fractions[index]
			fractions[index] = fraction
		}
		overallTotal := int64(0)
		if !hls {
			overallTotal = total
		}
		manager.progress(job.ID, completedBytes, overallTotal, aggregateFraction/float64(len(bundle.assets)))
	}
	worker := func() {
		defer group.Done()
		for index := range queue {
			if workCtx.Err() != nil {
				return
			}
			asset := bundle.assets[index]
			target := filepath.Join(directory, asset.name)
			var size int64
			var transferErr error
			if asset.data != nil {
				transferErr = manager.storage.check(directory, int64(len(asset.data)))
				if transferErr == nil {
					transferErr = nativeDownloadWrite(target, asset.data)
				}
				size = int64(len(asset.data))
			} else {
				size, transferErr = manager.downloadFile(workCtx, asset.address, media.Referer, target, asset.key, func(bytes, total int64) {
					report(index, bytes, total, false)
				})
			}
			if transferErr != nil {
				stateMu.Lock()
				if failure == nil {
					failure = transferErr
					cancel()
				}
				stateMu.Unlock()
				return
			}
			report(index, size, size, true)
		}
	}
	workers := min(8, len(bundle.assets))
	if !hls {
		workers = 1
	}
	group.Add(workers)
	for i := 0; i < workers; i++ {
		go worker()
	}
	for index := range bundle.assets {
		select {
		case queue <- index:
		case <-workCtx.Done():
		}
		if workCtx.Err() != nil {
			break
		}
	}
	close(queue)
	group.Wait()
	if failure != nil {
		return nativeDownloadResult{}, failure
	}
	if err := ctx.Err(); err != nil {
		return nativeDownloadResult{}, err
	}
	for name, body := range bundle.playlists {
		if err := manager.storage.check(directory, int64(len(body))); err != nil {
			return nativeDownloadResult{}, err
		}
		if err := nativeDownloadWrite(filepath.Join(directory, name), body); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	manager.progress(job.ID, completedBytes, completedBytes, 1)
	return nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}, nil
}

func nativeDownloadValidator(header http.Header) string {
	if value := header.Get("ETag"); value != "" && !strings.HasPrefix(value, "W/") {
		return value
	}
	if value := header.Get("Last-Modified"); value != "" {
		if _, err := http.ParseTime(value); err == nil {
			return value
		}
	}
	return ""
}

func nativeDownloadRange(value string) (int64, int64, int64, bool) {
	var start, end, total int64
	if count, err := fmt.Sscanf(value, "bytes %d-%d/%d", &start, &end, &total); err != nil || count != 3 {
		return 0, 0, 0, false
	}
	return start, end, total, start >= 0 && end >= start && total > end
}

func (manager *nativeDownloads) downloadFile(ctx context.Context, address, referer, target string, key bool, progress func(int64, int64)) (int64, error) {
	var retry, restarts int
	for {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		var metadata nativeDownloadFileState
		if data, err := os.ReadFile(target + ".json"); err == nil {
			_ = json.Unmarshal(data, &metadata)
		}
		if metadata.URL != "" && nativeDownloadStableURL(metadata.URL) != nativeDownloadStableURL(address) {
			metadata = nativeDownloadFileState{}
		}
		if metadata.Complete {
			if info, err := os.Stat(target); err == nil && info.Size() == metadata.Total && info.Size() > 0 && (!key || info.Size() == 16) {
				progress(info.Size(), info.Size())
				return info.Size(), nil
			}
		}
		offset := int64(0)
		if restarts == 0 && metadata.Validator != "" && !key {
			if info, err := os.Stat(target + ".part"); err == nil && info.Size() > 0 && (metadata.Total <= 0 || info.Size() <= metadata.Total) {
				offset = info.Size()
			}
		}
		size, restart, err := manager.downloadFileAttempt(ctx, address, referer, target, key, offset, metadata, progress)
		if restart {
			restarts++
			if restarts > 1 {
				return size, errors.New("服务器无法恢复下载，请重试")
			}
			continue
		}
		if ctx.Err() != nil {
			return size, ctx.Err()
		}
		if err == nil || retry >= 3 || !nativeDownloadRetryable(err) {
			return size, err
		}
		if waitErr := manager.retryDelay(ctx, retry); waitErr != nil {
			return size, waitErr
		}
		retry++
	}
}
func (manager *nativeDownloads) downloadFileAttempt(ctx context.Context, address, referer, target string, key bool, offset int64, old nativeDownloadFileState, progress func(int64, int64)) (int64, bool, error) {
	if !IsProviderHTTPMediaURL(address) {
		return 0, false, errors.New("媒体下载地址无效")
	}
	if err := manager.policy.acquire(ctx); err != nil {
		return 0, false, err
	}
	defer manager.policy.release()
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	inactivity := time.AfterFunc(30*time.Second, cancel)
	defer inactivity.Stop()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return 0, false, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	if offset > 0 {
		request.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		request.Header.Set("If-Range", old.Validator)
	}
	client := *manager.engine.downloader.clientForContext(requestCtx)
	client.Timeout = 0
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		if ctx.Err() != nil {
			return 0, false, ctx.Err()
		}
		if requestCtx.Err() != nil {
			client.CloseIdleConnections()
			return 0, false, fmt.Errorf("下载连接 30 秒没有响应，请检查网络后继续：%w", context.DeadlineExceeded)
		}
		var transport *url.Error
		if errors.As(err, &transport) {
			return 0, false, fmt.Errorf("下载连接失败：%w", transport.Err)
		}
		return 0, false, err
	}
	defer response.Body.Close()
	if offset > 0 && (response.StatusCode == http.StatusRequestedRangeNotSatisfiable || response.StatusCode == http.StatusPreconditionFailed) {
		return 0, true, nil
	}
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, false, nativeDownloadError(response.StatusCode)
	}
	if response.StatusCode == http.StatusOK {
		offset = 0
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return 0, false, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if !key && (strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json")) {
		return 0, false, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	total := response.ContentLength
	validator := nativeDownloadValidator(response.Header)
	if response.StatusCode == http.StatusPartialContent {
		start, end, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != offset || (response.ContentLength >= 0 && response.ContentLength != end-start+1) {
			return 0, false, errors.New("服务器返回的续传范围不正确，已停止下载")
		}
		if offset > 0 && ((validator != "" && validator != old.Validator) || (old.Total > 0 && old.Total != full)) {
			return 0, true, nil
		}
		total = full
	}
	if key && (total > 64 || offset > 0) {
		return 0, false, errors.New("视频密钥格式无效")
	}
	required := total - offset
	if total < 0 {
		required = 1 << 20
	}
	reservation, err := manager.storage.reserve(filepath.Dir(target), max(0, required))
	if err != nil {
		return 0, false, err
	}
	defer reservation.release()
	metadata := nativeDownloadFileState{URL: address, Validator: validator, Total: total}
	encoded, _ := json.Marshal(metadata)
	if err := nativeDownloadWrite(target+".json", encoded); err != nil {
		return 0, false, err
	}
	flags := os.O_CREATE | os.O_WRONLY
	if offset == 0 {
		flags |= os.O_TRUNC
	} else {
		flags |= os.O_APPEND
	}
	file, err := os.OpenFile(target+".part", flags, 0600)
	if err != nil {
		return 0, false, errors.New("无法写入下载文件，请检查存储空间")
	}
	received := offset
	buffer := make([]byte, 16<<10)
	for {
		if err = ctx.Err(); err != nil {
			break
		}
		inactivity.Reset(30 * time.Second)
		n, readErr := response.Body.Read(buffer)
		inactivity.Stop()
		if n > 0 {
			if err = manager.policy.waitBytes(ctx, n); err != nil {
				break
			}
			if err = reservation.ensure(int64(n)); err != nil {
				break
			}
			if key && received+int64(n) > 64 {
				err = errors.New("视频密钥过大")
				break
			}
			if total >= 0 && received+int64(n) > total {
				err = errors.New("服务器返回的视频体积超出预期，已停止下载")
				break
			}
			written, writeErr := file.Write(buffer[:n])
			reservation.consume(int64(written))
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			progress(received, total)
		}
		if readErr != nil {
			if readErr != io.EOF {
				if ctx.Err() == nil {
					client.CloseIdleConnections()
				}
				err = fmt.Errorf("媒体文件未接收完整，点击继续下载：%w", io.ErrUnexpectedEOF)
			}
			break
		}
	}
	if err == nil {
		err = requestCtx.Err()
	}
	if err == nil && (received == 0 || (total >= 0 && received != total)) {
		err = fmt.Errorf("媒体文件未接收完整，点击继续下载：%w", io.ErrUnexpectedEOF)
	}
	if err == nil && key && received != 16 {
		err = errors.New("视频密钥长度无效")
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return received, false, err
	}
	if closeErr != nil {
		return received, false, closeErr
	}
	if err = os.Rename(target+".part", target); err != nil {
		return received, false, err
	}
	metadata.Complete, metadata.Total = true, received
	encoded, _ = json.Marshal(metadata)
	if err = nativeDownloadWrite(target+".json", encoded); err != nil {
		return received, false, err
	}
	return received, false, nil
}

func (manager *nativeDownloads) downloadPlaylist(ctx context.Context, address, referer string) (string, string, error) {
	for retry := 0; ; retry++ {
		body, base, err := manager.engine.downloader.fetchMediaPlaylist(ctx, address, referer)
		if ctx.Err() != nil {
			return "", "", ctx.Err()
		}
		if err == nil || retry >= 3 || !nativeDownloadRetryable(err) {
			return body, base, err
		}
		if waitErr := manager.retryDelay(ctx, retry); waitErr != nil {
			return "", "", waitErr
		}
	}
}
