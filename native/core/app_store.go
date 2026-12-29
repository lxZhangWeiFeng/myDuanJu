package core

import (
	"bytes"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

const (
	nativeStoreWALVersion     = 1
	nativeStoreMaxFileSize    = 64 << 20
	nativeStoreMaxWALSize     = 128 << 20
	nativeStoreMaxRequestSize = (128 << 20) + (1 << 20)
)

var (
	errNativeStoreCorrupt = errors.New("本地存储文件无法解析，原文件已保留")
	nativeStoreSequence   atomic.Uint64
)

type nativeStoreBackend interface {
	exists() (bool, error)
	read(string) (any, error)
	readWithStatus(string) (any, bool, error)
	write(string, json.RawMessage, bool) error
	patch(string, json.RawMessage, bool) error
	patchLibrary(string, map[string]json.RawMessage) error
	flush() error
	compact(string) error
	quarantine(string) error
	replaceAll(map[string]json.RawMessage) error
	remove(string) error
	dump() (map[string]string, error)
	close() error
	reopen() error
}

type nativeWALStore struct {
	mu                 sync.Mutex
	deltas             map[string]nativeDeltaStats
	pending            map[string]bool
	root               string
	walPath            string
	replaceLibraryFile func(string, []byte, bool, bool) error
	closed             bool
	lastCorruptWALHash string
}

type nativeStoreTransaction struct {
	Version   int                        `json:"version"`
	ID        string                     `json:"id"`
	Operation string                     `json:"operation"`
	Name      string                     `json:"name,omitempty"`
	Value     json.RawMessage            `json:"value,omitempty"`
	Files     map[string]json.RawMessage `json:"files,omitempty"`
	Undo      *nativeLibraryUndo         `json:"undo,omitempty"`
	Flush     bool                       `json:"flush,omitempty"`
}

type nativeStoreWALRecord struct {
	Payload json.RawMessage `json:"payload"`
	SHA256  string          `json:"sha256"`
}

func openNativeStoreBackend(directory string) (nativeStoreBackend, error) {
	return newNativeWALStore(directory)
}

func newNativeWALStore(directory string) (*nativeWALStore, error) {
	root, err := filepath.Abs(directory)
	if err != nil {
		return nil, err
	}
	root = filepath.Clean(root)
	store := &nativeWALStore{root: root, walPath: filepath.Join(root, "store.wal"), closed: true, replaceLibraryFile: replaceNativeStoreFile}
	if err := store.reopen(); err != nil {
		return nil, err
	}
	return store, nil
}

func (store *nativeWALStore) reopen() error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if !store.closed {
		return nil
	}
	root := store.root
	store.deltas = make(map[string]nativeDeltaStats)
	store.pending = make(map[string]bool)
	store.lastCorruptWALHash = ""
	if err := store.restorePreviousLocked(); err != nil {
		return err
	}
	if err := os.MkdirAll(root, 0700); err != nil {
		return err
	}
	info, err := os.Lstat(root)
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return errors.New("本地存储目录无效")
	}
	if err := os.RemoveAll(root + ".wal-stage"); err != nil {
		return err
	}
	_ = os.RemoveAll(root + ".wal-previous")
	if err := store.recoverLocked(); err != nil {
		return err
	}
	if err := store.cleanTemporaryFilesLocked(); err != nil {
		return err
	}
	store.closed = false
	return nil
}

func validateNativeStoreName(name string) (string, error) {
	name = strings.ReplaceAll(name, `\`, "/")
	if name == "" || strings.ContainsRune(name, 0) || strings.HasPrefix(name, "/") || filepath.IsAbs(name) || filepath.VolumeName(name) != "" {
		return "", errors.New("本地存储路径无效")
	}
	parts := strings.Split(name, "/")
	for _, part := range parts {
		if part == "" || part == "." || part == ".." || strings.Contains(part, ":") || isNativeDeltaFile(part) {
			return "", errors.New("本地存储路径无效")
		}
	}
	clean := filepath.Clean(filepath.Join(parts...))
	if clean == "." || clean == ".." || filepath.IsAbs(clean) || strings.HasPrefix(clean, ".."+string(filepath.Separator)) ||
		clean == "store.wal" || clean == "store.wal.bak" || strings.HasPrefix(clean, "store.wal"+string(filepath.Separator)) {
		return "", errors.New("本地存储路径无效")
	}
	return clean, nil
}

func (store *nativeWALStore) target(name string, createParents bool) (string, error) {
	clean, err := validateNativeStoreName(name)
	if err != nil {
		return "", err
	}
	parts := strings.Split(filepath.ToSlash(clean), "/")
	current := store.root
	for index, part := range parts {
		current = filepath.Join(current, part)
		info, statErr := os.Lstat(current)
		if os.IsNotExist(statErr) {
			if createParents && index < len(parts)-1 {
				if err := os.Mkdir(current, 0700); err != nil && !os.IsExist(err) {
					return "", err
				}
				info, statErr = os.Lstat(current)
			} else {
				return filepath.Join(store.root, clean), nil
			}
		}
		if statErr != nil {
			return "", statErr
		}
		if info.Mode()&os.ModeSymlink != 0 || index < len(parts)-1 && !info.IsDir() {
			return "", errors.New("本地存储路径无效")
		}
	}
	return current, nil
}

func (store *nativeWALStore) restorePreviousLocked() error {
	if _, err := os.Lstat(store.root); !os.IsNotExist(err) {
		return err
	}
	previous := store.root + ".wal-previous"
	info, err := os.Lstat(previous)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return errors.New("本地存储回滚目录无效")
	}
	return os.Rename(previous, store.root)
}

func (store *nativeWALStore) ensureOpenLocked() error {
	if store.closed {
		return errors.New("本地存储已关闭")
	}
	if err := store.restorePreviousLocked(); err != nil {
		return err
	}
	return store.recoverLocked()
}

func (store *nativeWALStore) exists() (bool, error) {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return false, err
	}
	entries, err := os.ReadDir(store.root)
	if err != nil {
		return false, err
	}
	for _, entry := range entries {
		name := entry.Name()
		if name == "users" || name == "users.json" || name == "users.json.bak" || name == "settings.json" || name == "settings.json.bak" || strings.HasSuffix(name, ".corrupt") {
			return true, nil
		}
	}
	return false, nil
}

func (store *nativeWALStore) read(name string) (any, error) {
	value, _, err := store.readWithStatus(name)
	return value, err
}

func (store *nativeWALStore) readWithStatus(name string) (any, bool, error) {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return nil, false, err
	}
	file, err := store.target(name, false)
	if err != nil {
		return nil, false, err
	}
	data, fallback, err := store.mergedLocked(file)
	if err != nil || data == nil {
		return nil, fallback, err
	}
	var value any
	err = json.Unmarshal(data, &value)
	return value, fallback, err
}

func (store *nativeWALStore) snapshotLocked(file string) (json.RawMessage, bool, error) {
	name := filepath.Base(file)
	found := false
	var corrupt error
	for _, candidate := range []string{file, file + ".bak"} {
		info, err := os.Lstat(candidate)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return nil, false, err
		}
		if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
			return nil, false, errors.New("本地存储文件类型无效")
		}
		found = true
		if info.Size() > nativeStoreMaxFileSize {
			if err := store.quarantineFileLocked(candidate); err != nil {
				return nil, false, fmt.Errorf("%w：%s：%v", errNativeStoreCorrupt, name, err)
			}
			corrupt = fmt.Errorf("%w：%s", errNativeStoreCorrupt, name)
			continue
		}
		data, err := os.ReadFile(candidate)
		if err != nil {
			return nil, false, err
		}
		if utf8.Valid(data) && json.Valid(data) {
			return data, candidate != file || bytes.Equal(bytes.TrimSpace(data), []byte("null")), nil
		}
		if err := store.quarantineFileLocked(candidate); err != nil {
			return nil, false, fmt.Errorf("%w：%s：%v", errNativeStoreCorrupt, name, err)
		}
		corrupt = fmt.Errorf("%w：%s", errNativeStoreCorrupt, name)
	}
	if found {
		if corrupt != nil {
			return nil, false, corrupt
		}
		return nil, false, fmt.Errorf("%w：%s", errNativeStoreCorrupt, name)
	}
	entries, err := os.ReadDir(filepath.Dir(file))
	if err != nil && !os.IsNotExist(err) {
		return nil, false, err
	}
	wal := store.deltaPath(file)
	for _, entry := range entries {
		if !strings.HasSuffix(entry.Name(), ".corrupt") {
			continue
		}
		if strings.HasPrefix(entry.Name(), name+".") || wal != "" && strings.HasPrefix(entry.Name(), filepath.Base(wal)+".") {
			return nil, true, nil
		}
	}
	return nil, false, nil
}

func (store *nativeWALStore) write(name string, value json.RawMessage, flush bool) error {
	clean, err := validateNativeStoreName(name)
	if err != nil {
		return err
	}
	if len(value) == 0 || !utf8.Valid(value) || !json.Valid(value) {
		return errors.New("本地存储内容无效")
	}
	if len(value) > nativeStoreMaxFileSize {
		return errors.New("本地存储内容超过大小限制")
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	return store.transactLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, Operation: "write", Name: clean,
		Value: append(json.RawMessage(nil), value...), Flush: flush,
	}, flush)
}

func (store *nativeWALStore) quarantine(name string) error {
	clean, err := validateNativeStoreName(name)
	if err != nil {
		return err
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	return store.transactLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, Operation: "quarantine", Name: clean, Flush: true,
	}, true)
}

func (store *nativeWALStore) replaceAll(files map[string]json.RawMessage) error {
	cleanFiles := make(map[string]json.RawMessage, len(files))
	for name, value := range files {
		clean, err := validateNativeStoreName(name)
		if err != nil {
			return err
		}
		if len(value) == 0 || !utf8.Valid(value) || !json.Valid(value) {
			return errors.New("本地存储内容无效")
		}
		if len(value) > nativeStoreMaxFileSize {
			return errors.New("本地存储内容超过大小限制")
		}
		if _, exists := cleanFiles[clean]; exists {
			return errors.New("本地存储路径重复")
		}
		cleanFiles[clean] = append(json.RawMessage(nil), value...)
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	return store.replaceAllLocked(cleanFiles)
}

func (store *nativeWALStore) remove(directory string) error {
	clean, err := validateNativeStoreName(directory)
	if err != nil {
		return err
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return err
	}
	return store.transactLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, Operation: "remove", Name: clean, Flush: true,
	}, true)
}

func (store *nativeWALStore) dump() (map[string]string, error) {
	store.mu.Lock()
	defer store.mu.Unlock()
	if err := store.ensureOpenLocked(); err != nil {
		return nil, err
	}
	files := map[string]string{}
	var shards []string
	err := filepath.WalkDir(store.root, func(file string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if file == store.root {
			return nil
		}
		if entry.Type()&os.ModeSymlink != 0 {
			if entry.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if entry.IsDir() {
			return nil
		}
		if filepath.Clean(file) == filepath.Clean(store.walPath) || strings.HasSuffix(entry.Name(), ".tmp") {
			return nil
		}
		if isNativeDeltaFile(entry.Name()) {
			if strings.HasSuffix(file, nativeDeltaSuffix) && entry.Type().IsRegular() {
				shards = append(shards, strings.TrimSuffix(file, nativeDeltaSuffix)+".json")
			}
			return nil
		}
		data, err := os.ReadFile(file)
		if err != nil {
			files[filepath.ToSlash(strings.TrimPrefix(file, store.root+string(filepath.Separator)))] = ""
			return nil
		}
		name := filepath.ToSlash(strings.TrimPrefix(file, store.root+string(filepath.Separator)))
		files[name] = string(data)
		return nil
	})
	if err != nil {
		return nil, err
	}
	for _, file := range shards {
		name, err := filepath.Rel(store.root, file)
		if err != nil {
			return nil, err
		}
		if _, err := store.target(name, false); err != nil {
			return nil, err
		}
		data, _, err := store.mergedLocked(file)
		if err != nil && !errors.Is(err, errNativeStoreCorrupt) {
			return nil, err
		}
		if data != nil {
			files[filepath.ToSlash(name)] = string(data)
		}
	}
	return files, nil
}

func (store *nativeWALStore) close() error {
	store.mu.Lock()
	defer store.mu.Unlock()
	if store.closed {
		return nil
	}
	store.closed = true
	return errors.Join(store.recoverLocked(), store.flushPendingLocked(""))
}

func (store *nativeWALStore) transactLocked(transaction nativeStoreTransaction, flush bool) error {
	transaction.ID = fmt.Sprintf("%d-%d", time.Now().UnixNano(), nativeStoreSequence.Add(1))
	if err := store.appendWALLocked(transaction, flush); err != nil {
		return err
	}
	if err := store.applyTransactionLocked(transaction); err != nil {
		return err
	}
	return store.clearWALLocked(flush)
}

func (store *nativeWALStore) appendWALLocked(transaction nativeStoreTransaction, flush bool) error {
	payload, err := json.Marshal(transaction)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(payload)
	encoded, err := json.Marshal(nativeStoreWALRecord{Payload: payload, SHA256: hex.EncodeToString(sum[:])})
	if err != nil {
		return err
	}
	encoded = append(encoded, '\n')
	if len(encoded) > nativeStoreMaxWALSize {
		return errors.New("本地存储事务超过日志大小限制")
	}
	file, err := os.OpenFile(store.walPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	written, writeErr := file.Write(encoded)
	if writeErr == nil && written != len(encoded) {
		writeErr = io.ErrShortWrite
	}
	if writeErr == nil && flush {
		writeErr = file.Sync()
	}
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	if transaction.Operation == "checkpoint" || transaction.Operation == "libraryUndo" {
		return syncNativeStoreDirectory(store.root)
	}
	return nil
}

func (store *nativeWALStore) recoverLocked() error {
	info, err := os.Lstat(store.walPath)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
		return errors.New("本地存储日志无效")
	}
	if info.Size() == 0 {
		return nil
	}
	if info.Size() > nativeStoreMaxWALSize {
		return errors.New("本地存储日志超过大小限制，原文件已保留")
	}
	data, err := os.ReadFile(store.walPath)
	if err != nil {
		return err
	}
	if len(data) == 0 {
		return nil
	}
	if !bytes.HasSuffix(data, []byte{'\n'}) {
		lastBreak := bytes.LastIndexByte(data, '\n')
		tail := data[lastBreak+1:]
		if _, decodeErr := decodeNativeStoreWALRecord(tail); decodeErr != nil {
			if err := store.preserveCorruptBytesLocked(store.walPath, tail); err != nil {
				return err
			}
			prefix := data[:max(0, lastBreak+1)]
			if err := replaceNativeStoreFile(store.walPath, prefix, true, false); err != nil {
				return err
			}
			data = prefix
		}
	}
	for _, line := range bytes.Split(data, []byte{'\n'}) {
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		transaction, err := decodeNativeStoreWALRecord(line)
		if err != nil {
			_ = store.preserveCorruptBytesLocked(store.walPath, data)
			return err
		}
		if err := store.applyTransactionLocked(transaction); err != nil {
			_ = store.preserveCorruptBytesLocked(store.walPath, data)
			return fmt.Errorf("恢复本地存储事务失败：%w", err)
		}
	}
	if err := store.clearWALLocked(true); err != nil {
		return err
	}
	return nil
}

func decodeNativeStoreWALRecord(data []byte) (nativeStoreTransaction, error) {
	var record nativeStoreWALRecord
	if err := json.Unmarshal(data, &record); err != nil {
		return nativeStoreTransaction{}, err
	}
	if len(record.Payload) == 0 || !utf8.Valid(record.Payload) || !json.Valid(record.Payload) {
		return nativeStoreTransaction{}, errors.New("本地存储日志内容无效")
	}
	sum := sha256.Sum256(record.Payload)
	actual, err := hex.DecodeString(record.SHA256)
	if err != nil || len(actual) != len(sum) || subtle.ConstantTimeCompare(actual, sum[:]) != 1 {
		return nativeStoreTransaction{}, errors.New("本地存储日志校验失败，原日志已保留")
	}
	var transaction nativeStoreTransaction
	if err := json.Unmarshal(record.Payload, &transaction); err != nil {
		return nativeStoreTransaction{}, err
	}
	if transaction.Version != nativeStoreWALVersion || transaction.ID == "" {
		return nativeStoreTransaction{}, errors.New("本地存储日志版本无效")
	}
	return transaction, nil
}

func (store *nativeWALStore) applyTransactionLocked(transaction nativeStoreTransaction) error {
	switch transaction.Operation {
	case "libraryUndo":
		return store.rollbackLibraryLocked(transaction)
	case "write", "checkpoint":
		if len(transaction.Value) == 0 || !utf8.Valid(transaction.Value) || !json.Valid(transaction.Value) {
			return errors.New("本地存储事务内容无效")
		}
		if len(transaction.Value) > nativeStoreMaxFileSize {
			return errors.New("本地存储内容超过大小限制")
		}
		if err := store.writeAtomicLocked(transaction.Name, transaction.Value, transaction.Flush); err != nil {
			return err
		}
		return store.clearDeltaLocked(filepath.Join(store.root, transaction.Name), transaction.Operation == "checkpoint")
	case "replaceAll":
		return store.replaceAllLocked(transaction.Files)
	case "quarantine":
		return store.quarantineLocked(transaction.Name)
	case "remove":
		return store.removeLocked(transaction.Name)
	default:
		return errors.New("本地存储事务类型无效")
	}
}

func (store *nativeWALStore) writeAtomicLocked(name string, data json.RawMessage, flush bool) error {
	if len(data) > nativeStoreMaxFileSize {
		return errors.New("本地存储内容超过大小限制")
	}
	target, err := store.target(name, true)
	if err != nil {
		return err
	}
	if current, readErr := os.ReadFile(target); readErr == nil {
		if bytes.Equal(current, data) {
			return nil
		}
		if len(current) > nativeStoreMaxFileSize || !utf8.Valid(current) || !json.Valid(current) {
			if err := store.quarantineFileLocked(target); err != nil {
				return err
			}
		}
	} else if readErr != nil && !os.IsNotExist(readErr) {
		return readErr
	}
	return replaceNativeStoreFile(target, data, flush, true)
}

func replaceNativeStoreFile(target string, data []byte, flush, backup bool) error {
	temporary, err := os.CreateTemp(filepath.Dir(target), ".store-write-*.tmp")
	if err != nil {
		return err
	}
	temporaryPath := temporary.Name()
	defer os.Remove(temporaryPath)
	if err := temporary.Chmod(0600); err != nil {
		_ = temporary.Close()
		return err
	}
	written, err := temporary.Write(data)
	if err == nil && written != len(data) {
		err = io.ErrShortWrite
	}
	if err == nil && flush {
		err = temporary.Sync()
	}
	closeErr := temporary.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if backup {
		info, err := os.Lstat(target)
		if err == nil {
			if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
				return errors.New("本地存储文件类型无效")
			}
			backup := target + ".bak"
			if backupInfo, backupErr := os.Lstat(backup); backupErr == nil {
				if backupInfo.Mode()&os.ModeSymlink != 0 || !backupInfo.Mode().IsRegular() {
					return errors.New("本地存储备份文件类型无效")
				}
				if err := os.Remove(backup); err != nil {
					return err
				}
			} else if !os.IsNotExist(backupErr) {
				return backupErr
			}
			if err := os.Rename(target, backup); err != nil {
				return err
			}
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	if err := os.Rename(temporaryPath, target); err != nil {
		return err
	}
	if flush {
		return syncNativeStoreDirectory(filepath.Dir(target))
	}
	return nil
}

func copyNativeStoreQuarantine(source, target string) error {
	before, err := os.Lstat(source)
	if err != nil {
		return err
	}
	if !before.Mode().IsRegular() {
		return errors.New("本地存储隔离文件类型无效")
	}
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	info, err := input.Stat()
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || !os.SameFile(before, info) {
		return errors.New("本地存储隔离文件已变更")
	}
	output, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	written, err := io.Copy(output, input)
	if err == nil && written != info.Size() {
		err = io.ErrShortWrite
	}
	if err == nil {
		err = output.Sync()
	}
	return errors.Join(err, output.Close())
}

func (store *nativeWALStore) replaceAllLocked(files map[string]json.RawMessage) error {
	for name, value := range files {
		if _, err := validateNativeStoreName(name); err != nil || len(value) == 0 || !utf8.Valid(value) || !json.Valid(value) {
			return errors.New("本地存储替换内容无效")
		}
	}
	stage, previous := store.root+".wal-stage", store.root+".wal-previous"
	if err := os.RemoveAll(stage); err != nil {
		return err
	}
	if err := os.Mkdir(stage, 0700); err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	staged := &nativeWALStore{root: stage}
	entries, err := os.ReadDir(store.root)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), ".corrupt") && entry.Type().IsRegular() {
			if err := copyNativeStoreQuarantine(filepath.Join(store.root, entry.Name()), filepath.Join(stage, entry.Name())); err != nil {
				return err
			}
		}
	}
	names := make([]string, 0, len(files))
	for name := range files {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if len(files[name]) > nativeStoreMaxFileSize {
			return errors.New("本地存储替换内容过大")
		}
		if err := staged.writeAtomicLocked(name, files[name], true); err != nil {
			return err
		}
	}
	for _, name := range names {
		file, err := staged.target(name, false)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(file)
		if err != nil || !bytes.Equal(data, files[name]) {
			return errors.New("本地存储替换校验失败")
		}
	}
	if err := syncNativeStoreDirectory(stage); err != nil {
		return err
	}
	if err := os.RemoveAll(previous); err != nil {
		return err
	}
	if err := os.Rename(store.root, previous); err != nil {
		return err
	}
	parent := filepath.Dir(store.root)
	if err = syncNativeStoreDirectory(parent); err == nil {
		err = os.Rename(stage, store.root)
	}
	if err != nil {
		return errors.Join(err, os.Rename(previous, store.root))
	}
	clear(store.pending)
	clear(store.deltas)
	if syncNativeStoreDirectory(parent) == nil {
		_ = os.RemoveAll(previous)
	}
	return nil
}

func (store *nativeWALStore) quarantineLocked(name string) error {
	file, err := store.target(name, false)
	if err != nil {
		return err
	}
	candidates := []string{file, file + ".bak"}
	if wal := store.deltaPath(file); wal != "" {
		candidates = append(candidates, wal)
		delete(store.pending, wal)
		delete(store.deltas, wal)
	}
	for _, candidate := range candidates {
		if err := store.quarantineFileLocked(candidate); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}

func (store *nativeWALStore) quarantineFileLocked(candidate string) error {
	info, err := os.Lstat(candidate)
	if os.IsNotExist(err) {
		return err
	}
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
		return errors.New("本地存储文件类型无效")
	}
	corrupt, err := uniqueNativeStoreCorruptPath(candidate)
	if err != nil {
		return err
	}
	if err := os.Rename(candidate, corrupt); err != nil {
		return err
	}
	return syncNativeStoreDirectory(filepath.Dir(candidate))
}

func (store *nativeWALStore) removeLocked(name string) error {
	target, err := store.target(name, false)
	if err != nil {
		return err
	}
	if store.deltaPath(target) != "" {
		if err := store.clearDeltaLocked(target, false); err != nil {
			return err
		}
		if err := os.Remove(target + ".bak"); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	info, err := os.Lstat(target)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return errors.New("本地存储路径无效")
	}
	if err := os.RemoveAll(target); err != nil {
		return err
	}
	if info.IsDir() {
		for path := range store.deltas {
			if strings.HasPrefix(path, target+string(filepath.Separator)) {
				delete(store.deltas, path)
				delete(store.pending, path)
			}
		}
	}
	return syncNativeStoreDirectory(filepath.Dir(target))
}

func (store *nativeWALStore) clearWALLocked(flush bool) error {
	file, err := os.OpenFile(store.walPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	var syncErr error
	if flush {
		syncErr = file.Sync()
	}
	closeErr := file.Close()
	if syncErr != nil {
		return syncErr
	}
	if closeErr != nil {
		return closeErr
	}
	if flush {
		return syncNativeStoreDirectory(store.root)
	}
	return nil
}

func (store *nativeWALStore) cleanTemporaryFilesLocked() error {
	return filepath.WalkDir(store.root, func(file string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if file == store.root || entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if strings.HasSuffix(entry.Name(), ".tmp") {
			return os.Remove(file)
		}
		return nil
	})
}

func (store *nativeWALStore) preserveCorruptBytesLocked(source string, data []byte) error {
	isWAL := filepath.Clean(source) == filepath.Clean(store.walPath)
	hash := ""
	if isWAL {
		sum := sha256.Sum256(data)
		hash = hex.EncodeToString(sum[:])
		if store.lastCorruptWALHash == hash {
			return nil
		}
		if nativeStoreHasCorruptReplica(source, int64(len(data)), sum) {
			store.lastCorruptWALHash = hash
			return nil
		}
	}
	target, err := uniqueNativeStoreCorruptPath(source)
	if err != nil {
		return err
	}
	file, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	written, writeErr := file.Write(data)
	if writeErr == nil && written != len(data) {
		writeErr = io.ErrShortWrite
	}
	if writeErr == nil {
		writeErr = file.Sync()
	}
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	_ = syncNativeStoreDirectory(filepath.Dir(target))
	if isWAL {
		store.lastCorruptWALHash = hash
	}
	return nil
}

func nativeStoreHasCorruptReplica(source string, size int64, want [32]byte) bool {
	directory := filepath.Dir(source)
	prefix := filepath.Base(source) + "."
	entries, err := os.ReadDir(directory)
	if err != nil {
		return false
	}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, prefix) || !strings.HasSuffix(name, ".corrupt") {
			continue
		}
		if entry.Type()&os.ModeSymlink != 0 || entry.IsDir() {
			continue
		}
		info, err := entry.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() != size {
			continue
		}
		existing, err := os.ReadFile(filepath.Join(directory, name))
		if err != nil {
			continue
		}
		if sha256.Sum256(existing) == want {
			return true
		}
	}
	return false
}

func uniqueNativeStoreCorruptPath(source string) (string, error) {
	for range 1000 {
		name := fmt.Sprintf("%s.%d.%d.corrupt", source, time.Now().UnixNano(), nativeStoreSequence.Add(1))
		if _, err := os.Lstat(name); os.IsNotExist(err) {
			return name, nil
		} else if err != nil {
			return "", err
		}
	}
	return "", errors.New("无法隔离损坏的本地存储文件")
}

func syncNativeStoreDirectory(directory string) error {
	if runtime.GOOS == "windows" {
		return nil
	}
	file, err := os.Open(directory)
	if err != nil {
		return err
	}
	err = file.Sync()
	closeErr := file.Close()
	if err != nil {
		return err
	}
	return closeErr
}
