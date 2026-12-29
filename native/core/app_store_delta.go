package core

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const (
	nativeDeltaSuffix     = ".delta.wal"
	nativeDeltaMaxRecords = 128
	nativeDeltaMaxBytes   = 256 << 10
)

type nativeDeltaStats struct {
	records  int
	size     int64
	fallback bool
}

type nativeDeltaRecord struct {
	Version  int             `json:"version"`
	Checksum string          `json:"checksum"`
	Payload  json.RawMessage `json:"payload"`
}

func isNativeDeltaFile(name string) bool {
	name = strings.ToLower(strings.TrimRight(name, ". "))
	return strings.HasSuffix(name, nativeDeltaSuffix) || strings.Contains(name, nativeDeltaSuffix+".")
}

func (store *nativeWALStore) deltaPath(file string) string {
	name, err := filepath.Rel(store.root, file)
	if err != nil {
		return ""
	}
	parts := strings.Split(filepath.ToSlash(name), "/")
	if len(parts) != 3 || parts[0] != "users" || (parts[2] != "history.json" && parts[2] != "favorites.json") {
		return ""
	}
	return strings.TrimSuffix(file, ".json") + nativeDeltaSuffix
}

func nativeDeltaSize(wal string) (int64, error) {
	info, err := os.Lstat(wal)
	if os.IsNotExist(err) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	if !info.Mode().IsRegular() || info.Size() > nativeStoreMaxWALSize {
		return 0, errors.New("本地存储增量日志无效，原文件已保留")
	}
	return info.Size(), nil
}

func encodeNativeDelta(data json.RawMessage, history bool) ([]byte, error) {
	if _, err := decodeNativeDeltaPatch(data, history); err != nil {
		return nil, err
	}
	payload, err := json.Marshal(data)
	if err != nil {
		return nil, err
	}
	if len(payload) > nativeStoreMaxFileSize {
		return nil, errors.New("本地存储增量内容超过大小限制")
	}
	sum := sha256.Sum256(payload)
	line, err := json.Marshal(nativeDeltaRecord{
		Version: nativeStoreWALVersion, Checksum: hex.EncodeToString(sum[:]), Payload: payload,
	})
	if err != nil {
		return nil, err
	}
	return append(line, '\n'), nil
}

func decodeNativeDelta(line []byte, history bool) (nativeDeltaPatch, error) {
	var record nativeDeltaRecord
	if json.Unmarshal(line, &record) != nil || record.Version != nativeStoreWALVersion {
		return nativeDeltaPatch{}, errors.New("本地存储增量日志版本无效")
	}
	sum := sha256.Sum256(record.Payload)
	if record.Checksum != hex.EncodeToString(sum[:]) {
		return nativeDeltaPatch{}, errors.New("本地存储增量日志校验失败")
	}
	return decodeNativeDeltaPatch(record.Payload, history)
}

func (store *nativeWALStore) readDeltasLocked(wal string, size int64) ([]nativeDeltaPatch, error) {
	stats := nativeDeltaStats{fallback: store.deltas[wal].fallback}
	if size == 0 {
		store.deltas[wal] = stats
		return nil, nil
	}
	data, err := os.ReadFile(wal)
	if err != nil {
		return nil, err
	}
	history := filepath.Base(wal) == "history"+nativeDeltaSuffix
	var patches []nativeDeltaPatch
	for rest := data; len(rest) != 0; {
		line, next, complete := bytes.Cut(rest, []byte{'\n'})
		patch, err := decodeNativeDelta(line, history)
		if !complete || err != nil {
			if err := store.preserveCorruptBytesLocked(wal, rest); err != nil {
				return nil, err
			}
			if err := replaceNativeStoreFile(wal, data[:stats.size], true, false); err != nil {
				return nil, err
			}
			delete(store.pending, wal)
			stats.fallback = true
			break
		}
		patches = append(patches, patch)
		stats.size += int64(len(line) + 1)
		stats.records++
		rest = next
	}
	store.deltas[wal] = stats
	return patches, nil
}

func (store *nativeWALStore) mergedLocked(file string, extra ...nativeDeltaPatch) (json.RawMessage, bool, error) {
	base, fallback, baseErr := store.snapshotLocked(file)
	wal := store.deltaPath(file)
	if wal == "" || (baseErr != nil && !errors.Is(baseErr, errNativeStoreCorrupt)) {
		return base, fallback, baseErr
	}
	size, err := nativeDeltaSize(wal)
	if err != nil {
		return nil, false, err
	}
	patches, err := store.readDeltasLocked(wal, size)
	if err != nil {
		return nil, false, err
	}
	fallback = fallback || store.deltas[wal].fallback || baseErr != nil
	patches = append(patches, extra...)
	if len(patches) == 0 {
		return base, fallback, baseErr
	}
	var merged json.RawMessage
	var recovered bool
	if filepath.Base(file) == "history.json" {
		merged, recovered, err = mergeNativeHistory(base, patches)
	} else {
		merged, recovered, err = store.mergeFavoritesLocked(file, base, patches)
	}
	return merged, fallback || recovered, err
}

func (store *nativeWALStore) patch(name string, data json.RawMessage, flush bool) error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	delta, err := store.prepareDeltaLocked(name, data)
	if err != nil {
		return err
	}
	if err := store.appendDeltaLocked(delta, flush); err != nil {
		return err
	}
	_ = store.autoCheckpointLocked(delta)
	return nil
}

type nativePreparedDelta struct {
	file, wal string
	line      []byte
	stats     nativeDeltaStats
}

func (store *nativeWALStore) prepareDeltaLocked(name string, data json.RawMessage) (nativePreparedDelta, error) {
	var delta nativePreparedDelta
	file, err := store.target(name, true)
	if err != nil {
		return delta, err
	}
	wal := store.deltaPath(file)
	if wal == "" {
		return delta, errors.New("该文件不支持增量写入")
	}
	history := filepath.Base(file) == "history.json"
	line, err := encodeNativeDelta(data, history)
	if err != nil {
		return delta, err
	}
	size, err := nativeDeltaSize(wal)
	if err != nil {
		return delta, err
	}
	if size != store.deltas[wal].size {
		if _, err := store.readDeltasLocked(wal, size); err != nil {
			return delta, err
		}
	}
	size = store.deltas[wal].size + int64(len(line))
	if size > nativeStoreMaxWALSize {
		return delta, errors.New("本地存储增量日志超过大小限制")
	}
	candidates := []string{file, file + ".bak"}
	if !history {
		legacy := filepath.Join(filepath.Dir(file), "followStates.json")
		candidates = append(candidates, legacy, legacy+".bak")
	}
	for _, path := range candidates {
		if info, err := os.Lstat(path); err == nil {
			if !info.Mode().IsRegular() {
				return delta, errors.New("本地存储文件类型无效")
			}
			size += min(info.Size(), nativeStoreMaxFileSize)
		} else if !os.IsNotExist(err) {
			return delta, err
		}
	}
	const maxJSONEscapeExpansion, collectionOverhead = 6, 64
	if size*maxJSONEscapeExpansion+collectionOverhead > nativeStoreMaxFileSize {
		patch, err := decodeNativeDeltaPatch(data, history)
		if err != nil {
			return delta, err
		}
		merged, _, err := store.mergedLocked(file, patch)
		if err != nil {
			return delta, err
		}
		if len(merged) > nativeStoreMaxFileSize {
			return delta, errors.New("本地存储内容超过大小限制")
		}
	}
	return nativePreparedDelta{file, wal, line, store.deltas[wal]}, nil
}

func (store *nativeWALStore) appendDeltaLocked(delta nativePreparedDelta, flush bool) error {
	wal, line, stats := delta.wal, delta.line, delta.stats
	if flush {
		if err := store.flushPendingLocked(wal); err != nil {
			return err
		}
	}
	out, err := os.OpenFile(wal, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	n, err := out.Write(line)
	if err == nil && n != len(line) {
		err = io.ErrShortWrite
	}
	if err == nil && flush {
		err = out.Sync()
	}
	err = errors.Join(err, out.Close())
	needDirectorySync := stats.size == 0 || store.pending[wal]
	if err == nil && flush && needDirectorySync {
		err = syncNativeStoreDirectory(filepath.Dir(wal))
	}
	if err != nil {
		rollback, openErr := os.OpenFile(wal, os.O_WRONLY, 0600)
		if openErr != nil {
			return errors.Join(err, openErr)
		}
		return errors.Join(err, rollback.Truncate(stats.size), rollback.Sync(), rollback.Close())
	}
	if flush {
		delete(store.pending, wal)
	} else {
		store.pending[wal] = needDirectorySync
	}
	stats.size += int64(n)
	stats.records++
	store.deltas[wal] = stats
	return nil
}

func (store *nativeWALStore) autoCheckpointLocked(delta nativePreparedDelta) error {
	stats := store.deltas[delta.wal]
	if stats.records >= nativeDeltaMaxRecords || stats.size >= nativeDeltaMaxBytes {
		return store.checkpointLocked(delta.file)
	}
	return nil
}

func (store *nativeWALStore) flushPendingLocked(except string) error {
	for wal, needDirectorySync := range store.pending {
		if wal == except {
			continue
		}
		if _, err := nativeDeltaSize(wal); err != nil {
			return err
		}
		out, err := os.OpenFile(wal, os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		if err := errors.Join(out.Sync(), out.Close()); err != nil {
			return err
		}
		if needDirectorySync {
			if err := syncNativeStoreDirectory(filepath.Dir(wal)); err != nil {
				return err
			}
		}
		delete(store.pending, wal)
	}
	return nil
}

func (store *nativeWALStore) flush() error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	return store.flushPendingLocked("")
}

func (store *nativeWALStore) compact(name string) error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	if err := store.flushPendingLocked(""); err != nil {
		return err
	}
	if name != "" {
		file, err := store.target(name, false)
		if err != nil {
			return err
		}
		return store.checkpointLocked(file)
	}
	return filepath.WalkDir(store.root, func(path string, entry os.DirEntry, err error) error {
		if err != nil || !entry.Type().IsRegular() || !strings.HasSuffix(path, nativeDeltaSuffix) {
			return err
		}
		file := strings.TrimSuffix(path, nativeDeltaSuffix) + ".json"
		if store.deltaPath(file) == "" {
			return nil
		}
		return store.checkpointLocked(file)
	})
}

func (store *nativeWALStore) checkpointLocked(file string) error {
	wal := store.deltaPath(file)
	if wal == "" {
		return errors.New("该文件不支持增量合并")
	}
	size, err := nativeDeltaSize(wal)
	if err != nil || size == 0 {
		return err
	}
	name, err := filepath.Rel(store.root, file)
	if err != nil {
		return err
	}
	if _, err := store.target(name, false); err != nil {
		return err
	}
	data, fallback, err := store.mergedLocked(file)
	if err != nil || store.deltas[wal].records == 0 {
		return err
	}
	if len(data) > nativeStoreMaxFileSize {
		return errors.New("本地存储内容超过大小限制")
	}
	if err := store.commitLibraryLocked(filepath.Dir(name), nil, filepath.Base(name), data); err != nil {
		return err
	}
	delete(store.pending, wal)
	store.deltas[wal] = nativeDeltaStats{fallback: fallback}
	return nil
}

func (store *nativeWALStore) clearDeltaLocked(file string, checkpoint bool) error {
	wal := store.deltaPath(file)
	if wal == "" {
		return nil
	}
	delete(store.deltas, wal)
	delete(store.pending, wal)
	if !checkpoint {
		if err := os.Remove(wal); os.IsNotExist(err) {
			return nil
		} else if err != nil {
			return err
		}
		return syncNativeStoreDirectory(filepath.Dir(wal))
	}
	if _, err := nativeDeltaSize(wal); err != nil {
		return err
	}
	out, err := os.OpenFile(wal, os.O_WRONLY|os.O_TRUNC, 0600)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	return errors.Join(out.Sync(), out.Close())
}
