package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func (job nativeDownloadJob) relativeDirectory() string {
	if job.Folder != "" {
		return filepath.FromSlash(job.Folder)
	}
	return job.ID
}

func (manager *nativeDownloads) jobDirectory(job nativeDownloadJob) string {
	return filepath.Join(manager.root, job.relativeDirectory())
}

func (manager *nativeDownloads) localFilesValid(record nativeDownloadRecord) bool {
	if record.Output != "" {
		info, err := os.Stat(manager.outputFile(record.Output))
		return err == nil && info.Mode().IsRegular() && info.Size() > 0 && (record.Bytes <= 0 || info.Size() == record.Bytes)
	}
	return manager.rawFilesValid(record)
}

func (manager *nativeDownloads) rawFilesValid(record nativeDownloadRecord) bool {
	if record.File == "" {
		return false
	}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	seen := map[string]bool{}
	var validate func(string, int) bool
	validate = func(name string, depth int) bool {
		if depth > 8 || len(seen) > 20100 || filepath.Base(name) != name || strings.ContainsAny(name, "/\\:") {
			return false
		}
		if seen[name] {
			return true
		}
		seen[name] = true
		file := filepath.Join(directory, name)
		info, err := os.Stat(file)
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
			return false
		}
		if name == "media.mp4" && record.Bytes > 0 && info.Size() != record.Bytes {
			return false
		}
		if !strings.HasSuffix(name, ".m3u8") {
			return true
		}
		if info.Size() > 4<<20 {
			return false
		}
		data, err := os.ReadFile(file)
		if err != nil || !strings.HasPrefix(strings.TrimSpace(string(data)), "#EXTM3U") {
			return false
		}
		for _, line := range strings.Split(string(data), "\n") {
			line = strings.TrimSpace(line)
			if line != "" && !strings.HasPrefix(line, "#") && !validate(line, depth+1) {
				return false
			}
			for _, match := range nativePlaylistURI.FindAllStringSubmatch(line, -1) {
				if !validate(match[1], depth+1) {
					return false
				}
			}
		}
		return true
	}
	return validate(record.File, 0)
}

type nativeDownloadControlResult struct {
	Completed []string          `json:"completed"`
	Failures  map[string]string `json:"failures"`
}

func (manager *nativeDownloads) removeMissingDownloads(source string, expected int) error {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return manager.loadErr
	}
	if manager.moving {
		return errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	type removal struct {
		job   *nativeDownloadRecord
		state string
	}
	var selected []removal
	for id, job := range manager.jobs {
		if job.Drama.Source != source || !job.missingSource() {
			continue
		}
		if manager.active[id] != nil || manager.converting[id] {
			return errors.New("文件正在使用或无法删除，请退出播放后重试")
		}
		selected = append(selected, removal{job, job.State})
	}
	if expected <= 0 || len(selected) != expected || nativeSourceAvailable(source) {
		return errors.New("站源或下载任务已变化，请刷新后重试")
	}
	for _, item := range selected {
		item.job.State = "removing"
	}
	if err := manager.saveLocked(); err != nil {
		for _, item := range selected {
			item.job.State = item.state
		}
		return err
	}
	var failure error
	for _, item := range selected {
		job := item.job
		if err := manager.removeFiles(*job); err != nil {
			failure = errors.New("文件正在使用或无法删除，请退出播放后重试")
			job.State, job.Error = "failed", failure.Error()
			continue
		}
		delete(manager.jobs, job.ID)
	}
	if err := manager.saveLocked(); err != nil {
		for _, item := range selected {
			manager.jobs[item.job.ID] = item.job
		}
		return err
	}
	return failure
}

func (manager *nativeDownloads) controlBatch(ctx context.Context, ids []string, command string) (nativeDownloadControlResult, error) {
	result := nativeDownloadControlResult{Completed: []string{}, Failures: map[string]string{}}
	if len(ids) == 0 || len(ids) > 500 {
		return result, errors.New("请选择 1 至 500 个下载任务")
	}
	switch command {
	case "pause", "resume", "remove", "archive", "restore":
	default:
		return result, errors.New("批量下载操作无效")
	}
	seen := map[string]bool{}
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		if ctx.Err() != nil {
			result.Failures[id] = "操作已停止，尚未处理此任务"
			continue
		}
		if err := manager.control(id, command); err != nil {
			result.Failures[id] = PublicError(err).Error()
		} else {
			result.Completed = append(result.Completed, id)
		}
	}
	return result, nil
}
