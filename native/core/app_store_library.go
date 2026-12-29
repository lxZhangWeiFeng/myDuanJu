package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"
)

type nativeLibraryUndo struct {
	Offsets     map[string]int64 `json:"offsets,omitempty"`
	Snapshot    string           `json:"snapshot,omitempty"`
	HadSnapshot bool             `json:"hadSnapshot,omitempty"`
}

func nativeLibraryDirectory(name string) (string, error) {
	clean, err := validateNativeStoreName(name)
	if err != nil || filepath.Dir(clean) != "users" {
		return "", errors.New("本地资料库路径无效")
	}
	return clean, nil
}

func (store *nativeWALStore) patchLibrary(directory string, files map[string]json.RawMessage) error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	directory, err := nativeLibraryDirectory(directory)
	if err != nil {
		return err
	}
	var deltas []nativePreparedDelta
	var snapshot string
	for _, name := range []string{"history.json", "favorites.json"} {
		if data, ok := files[name]; ok {
			delta, err := store.prepareDeltaLocked(filepath.Join(directory, name), data)
			if err != nil {
				return err
			}
			deltas = append(deltas, delta)
		}
	}
	expected := len(deltas)
	meta, hasMeta := files["syncMeta.json"]
	if hasMeta {
		if len(meta) > nativeStoreMaxFileSize || !utf8.Valid(meta) || !json.Valid(meta) || bytes.TrimSpace(meta)[0] != '{' {
			return errors.New("本地资料库同步信息无效")
		}
		snapshot = "syncMeta.json"
		expected++
	}
	if len(deltas) == 0 || len(files) != expected {
		return errors.New("本地资料库增量无效")
	}
	if err := store.flushPendingLocked(""); err != nil {
		return err
	}
	if err := store.commitLibraryLocked(directory, deltas, snapshot, meta); err != nil {
		return err
	}
	for _, delta := range deltas {
		if err := store.autoCheckpointLocked(delta); err != nil {
			break
		}
	}
	return nil
}

func (store *nativeWALStore) commitLibraryLocked(directory string, deltas []nativePreparedDelta, snapshot string, data json.RawMessage) error {
	undo := &nativeLibraryUndo{Offsets: make(map[string]int64), Snapshot: snapshot}
	for _, delta := range deltas {
		offset := delta.stats.size
		if _, err := os.Lstat(delta.wal); os.IsNotExist(err) {
			offset = -1
		} else if err != nil {
			return err
		}
		undo.Offsets[filepath.Base(delta.file)] = offset
	}
	var file, wal string
	if snapshot != "" {
		var err error
		file, err = store.target(filepath.Join(directory, snapshot), true)
		if err != nil {
			return err
		}
		for _, path := range []string{file, file + ".bak"} {
			info, err := os.Lstat(path)
			if os.IsNotExist(err) {
				continue
			}
			if err != nil {
				return err
			}
			if !info.Mode().IsRegular() {
				return errors.New("本地存储文件类型无效")
			}
			if path == file {
				undo.HadSnapshot = true
			}
		}
		wal = store.deltaPath(file)
	}
	tx := nativeStoreTransaction{Version: nativeStoreWALVersion, ID: fmt.Sprintf("%d-%d", time.Now().UnixNano(), nativeStoreSequence.Add(1)), Operation: "libraryUndo", Name: directory, Undo: undo}
	if err := store.appendWALLocked(tx, true); err != nil {
		return err
	}
	rollback := func(cause error) error {
		if err := store.rollbackLibraryLocked(tx); err != nil {
			return errors.Join(cause, err)
		}
		return errors.Join(cause, store.clearWALLocked(true))
	}
	for _, delta := range deltas {
		if err := store.appendDeltaLocked(delta, true); err != nil {
			return rollback(err)
		}
	}
	suffix := "." + tx.ID + ".tmp"
	if undo.HadSnapshot {
		if err := os.Rename(file, file+suffix); err != nil {
			return rollback(err)
		}
	}
	if wal != "" {
		if err := os.Rename(wal, wal+suffix); err != nil {
			return rollback(err)
		}
	}
	if undo.HadSnapshot || wal != "" {
		if err := syncNativeStoreDirectory(filepath.Dir(file)); err != nil {
			return rollback(err)
		}
	}
	if wal != "" {
		if err := store.replaceLibraryFile(wal, nil, true, false); err != nil {
			return rollback(err)
		}
	}
	if file != "" {
		if err := store.replaceLibraryFile(file, data, true, false); err != nil {
			return rollback(err)
		}
	}
	if err := store.replaceLibraryFile(store.walPath, nil, true, false); err != nil {
		journalErr := store.appendWALLocked(tx, true)
		return rollback(errors.Join(err, journalErr))
	}
	if undo.HadSnapshot {
		_ = os.Rename(file+suffix, file+".bak")
	}
	if wal != "" {
		_ = os.Remove(wal + suffix)
	}
	return nil
}

func (store *nativeWALStore) rollbackLibraryLocked(tx nativeStoreTransaction) error {
	directory, err := nativeLibraryDirectory(tx.Name)
	undo := tx.Undo
	if err != nil || undo == nil || tx.ID == "" || strings.ContainsAny(tx.ID, `/\:`) {
		return errors.New("本地资料库回滚日志无效")
	}
	for name, offset := range undo.Offsets {
		if (name != "history.json" && name != "favorites.json") || offset < -1 || offset > nativeStoreMaxWALSize {
			return errors.New("本地资料库回滚位置无效")
		}
		file, err := store.target(filepath.Join(directory, name), false)
		if err != nil {
			return err
		}
		wal := store.deltaPath(file)
		size, err := nativeDeltaSize(wal)
		if err != nil {
			return err
		}
		if offset < 0 {
			if err := os.Remove(wal); err != nil && !os.IsNotExist(err) {
				return err
			}
		} else if size < offset {
			return errors.New("本地资料库增量日志不完整")
		} else if _, err := os.Lstat(wal); err == nil {
			out, err := os.OpenFile(wal, os.O_WRONLY, 0600)
			if err != nil {
				return err
			}
			if err := errors.Join(out.Truncate(offset), out.Sync(), out.Close()); err != nil {
				return err
			}
		} else if !os.IsNotExist(err) {
			return err
		}
		store.deltas[wal] = nativeDeltaStats{fallback: store.deltas[wal].fallback}
		delete(store.pending, wal)
	}
	if name := undo.Snapshot; name != "" {
		if name != "syncMeta.json" && name != "history.json" && name != "favorites.json" {
			return errors.New("本地资料库回滚文件无效")
		}
		file, err := store.target(filepath.Join(directory, name), false)
		if err != nil {
			return err
		}
		for _, path := range []string{file, store.deltaPath(file)} {
			if path == "" {
				continue
			}
			if path == file && !undo.HadSnapshot {
				err = os.Remove(path)
			} else {
				err = os.Rename(path+"."+tx.ID+".tmp", path)
			}
			if err != nil && !os.IsNotExist(err) {
				return err
			}
		}
	}
	return syncNativeStoreDirectory(filepath.Join(store.root, directory))
}
