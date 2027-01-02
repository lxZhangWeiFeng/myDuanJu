package core

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/gotd/td/session"
)

type telegramSessionStorage struct {
	mu   sync.Mutex
	path string
}

func telegramPrivateDirectory(directory string) error {
	if err := os.MkdirAll(directory, 0700); err != nil {
		return err
	}
	info, err := os.Lstat(directory)
	if err != nil {
		return err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("Telegram 私有目录无效")
	}
	return os.Chmod(directory, 0700)
}

func telegramPrivateRead(file string, maxBytes int64) ([]byte, error) {
	info, err := os.Lstat(file)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > maxBytes {
		return nil, errors.New("Telegram 私有文件无效")
	}
	if err := os.Chmod(file, 0600); err != nil {
		return nil, err
	}
	handle, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer handle.Close()
	data, err := io.ReadAll(io.LimitReader(handle, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > maxBytes {
		return nil, errors.New("Telegram 私有文件过大")
	}
	return data, nil
}

func telegramWriteFile(file string, data []byte, syncFile bool) error {
	if err := telegramPrivateDirectory(filepath.Dir(file)); err != nil {
		return err
	}
	temporary, err := os.CreateTemp(filepath.Dir(file), ".telegram-*")
	if err != nil {
		return err
	}
	name := temporary.Name()
	defer os.Remove(name)
	if err := temporary.Chmod(0600); err != nil {
		_ = temporary.Close()
		return err
	}
	if _, err := temporary.Write(data); err != nil {
		_ = temporary.Close()
		return err
	}
	if syncFile {
		if err := temporary.Sync(); err != nil {
			_ = temporary.Close()
			return err
		}
	}
	if err := temporary.Close(); err != nil {
		return err
	}
	return os.Rename(name, file)
}

func telegramPrivateWrite(file string, data []byte) error {
	return telegramWriteFile(file, data, true)
}

func telegramCacheWrite(file string, data []byte) error {
	return telegramWriteFile(file, data, false)
}

func (storage *telegramSessionStorage) LoadSession(ctx context.Context) ([]byte, error) {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	data, err := telegramPrivateRead(storage.path, 4<<20)
	if os.IsNotExist(err) {
		return nil, session.ErrNotFound
	}
	return data, err
}

func (storage *telegramSessionStorage) StoreSession(ctx context.Context, data []byte) error {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	return telegramPrivateWrite(storage.path, data)
}

func (storage *telegramSessionStorage) clear() error {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	err := os.Remove(storage.path)
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

func (credentials telegramCredentials) validate() error {
	if credentials.APIID < 1 || int64(credentials.APIID) > 2147483647 {
		return errors.New("Telegram apiId 必须为正整数")
	}
	if len(credentials.APIHash) != 32 {
		return errors.New("Telegram apiHash 必须为 32 位十六进制字符")
	}
	if _, err := hex.DecodeString(credentials.APIHash); err != nil {
		return errors.New("Telegram apiHash 必须为 32 位十六进制字符")
	}
	return nil
}

func telegramLoadCredentials(directory string) (telegramCredentials, error) {
	var credentials telegramCredentials
	data, err := telegramPrivateRead(filepath.Join(directory, "credentials.json"), 4096)
	if os.IsNotExist(err) {
		return credentials, nil
	}
	if err != nil {
		return credentials, err
	}
	if err := json.Unmarshal(data, &credentials); err != nil {
		return credentials, fmt.Errorf("Telegram 凭据文件无效: %w", err)
	}
	credentials.APIHash = strings.ToLower(strings.TrimSpace(credentials.APIHash))
	return credentials, credentials.validate()
}
