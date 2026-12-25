package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync"
)

const nativeStorageReserve = 128 << 20

var errNativeStorageSpace = errors.New("存储空间不足，已停止操作以保护现有文件，请清理空间后重试")

type nativeDownloadStorage struct {
	mu       sync.Mutex
	reserved int64
	free     func(string) int64
}

func nativeExistingDirectory(directory string) (string, error) {
	if !filepath.IsAbs(directory) {
		return "", errors.New("存储目录无效")
	}
	for {
		info, err := os.Stat(directory)
		if err == nil {
			if !info.IsDir() {
				return "", errors.New("存储目录无效")
			}
			return directory, nil
		}
		if !os.IsNotExist(err) || filepath.Dir(directory) == directory {
			return "", errors.New("无法读取存储空间，请检查存储设备")
		}
		directory = filepath.Dir(directory)
	}
}

func (storage *nativeDownloadStorage) checkLocked(directory string, required int64) error {
	if required < 0 || required > (1<<62)-nativeStorageReserve-storage.reserved {
		return errNativeStorageSpace
	}
	path, err := nativeExistingDirectory(directory)
	if err != nil {
		return err
	}
	query := storage.free
	if query == nil {
		query = nativeFreeSpace
	}
	free := query(path)
	if free < 0 {
		return errors.New("无法读取存储空间，请检查存储设备")
	}
	if free < required+nativeStorageReserve+storage.reserved {
		return errNativeStorageSpace
	}
	return nil
}

func (storage *nativeDownloadStorage) check(directory string, required int64) error {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	return storage.checkLocked(directory, required)
}

type nativeStorageReservation struct {
	storage   *nativeDownloadStorage
	directory string
	remaining int64
}

func (storage *nativeDownloadStorage) reserve(directory string, required int64) (*nativeStorageReservation, error) {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	if err := storage.checkLocked(directory, required); err != nil {
		return nil, err
	}
	storage.reserved += required
	return &nativeStorageReservation{storage: storage, directory: directory, remaining: required}, nil
}

func (reservation *nativeStorageReservation) ensure(count int64) error {
	storage := reservation.storage
	storage.mu.Lock()
	defer storage.mu.Unlock()
	if reservation.remaining >= count {
		return nil
	}
	additional := max(count-reservation.remaining, 1<<20)
	if err := storage.checkLocked(reservation.directory, additional); err != nil {
		return err
	}
	storage.reserved += additional
	reservation.remaining += additional
	return nil
}

func (reservation *nativeStorageReservation) consume(count int64) {
	storage := reservation.storage
	storage.mu.Lock()
	count = min(count, reservation.remaining)
	storage.reserved -= count
	reservation.remaining -= count
	storage.mu.Unlock()
}

func (reservation *nativeStorageReservation) release() {
	storage := reservation.storage
	storage.mu.Lock()
	storage.reserved -= reservation.remaining
	reservation.remaining = 0
	storage.mu.Unlock()
}

func nativeDirectoryBytes(ctx context.Context, root string) (int64, error) {
	var bytes int64
	err := filepath.WalkDir(root, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if entry.Type()&os.ModeSymlink != 0 {
			return errors.New("下载目录中包含符号链接，无法安全处理")
		}
		if !entry.IsDir() {
			info, err := entry.Info()
			if err != nil || !info.Mode().IsRegular() {
				return errors.New("无法读取下载文件，请检查存储设备")
			}
			if info.Size() > (1<<62)-bytes {
				return errNativeStorageSpace
			}
			bytes += info.Size()
		}
		return nil
	})
	return bytes, err
}
