package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"path"
	"strings"
	"time"
)

var errPythonPyPINoWheel = errors.New("此版本在 PyPI 没有可用的纯 Python wheel")

func pythonPyPIAddress(u *url.URL, host string) bool {
	return u != nil && u.Scheme == "https" && u.Host == host && u.User == nil && u.RawQuery == "" && u.Fragment == ""
}

func (d *Downloader) fetchPythonPyPI(ctx context.Context, address, host string, limit int) ([]byte, error) {
	req, err := http.NewRequestWithContext(withPublicNetworkOnly(ctx), http.MethodGet, address, nil)
	if err != nil || !pythonPyPIAddress(req.URL, host) {
		return nil, errors.New("PyPI 依赖下载地址无效")
	}
	client := *d.client
	client.Jar = nil
	previous := client.CheckRedirect
	client.CheckRedirect = func(next *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !pythonPyPIAddress(next.URL, host) {
			return errors.New("PyPI 依赖下载重定向无效")
		}
		if previous != nil {
			return previous(next, via)
		}
		return nil
	}
	response, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("访问 PyPI 失败：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusNotFound && host == "pypi.org" {
		return nil, errors.New("PyPI 未找到此依赖版本")
	}
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("访问 PyPI 失败，HTTP %d", response.StatusCode)
	}
	if response.ContentLength > int64(limit) {
		return nil, errPythonWheelLarge
	}
	return readLimitedBody(response.Body, limit)
}

type pythonPyPIWheel struct {
	Filename string `json:"filename"`
	URL      string `json:"url"`
	Kind     string `json:"packagetype"`
	Size     int    `json:"size"`
	Yanked   bool   `json:"yanked"`
	Digests  struct {
		SHA256 string `json:"sha256"`
	} `json:"digests"`
}

func (wheel pythonPyPIWheel) usable(id, version string) bool {
	name, tag := pythonWheelFilename(wheel.Filename)
	if wheel.Yanked || wheel.Kind != "bdist_wheel" || name != id || !strings.EqualFold(tag, version) ||
		wheel.Size <= 0 || wheel.Size > pythonWheelBytes || !moduleIndexHash.MatchString(wheel.Digests.SHA256) {
		return false
	}
	u, err := url.Parse(wheel.URL)
	return err == nil && pythonPyPIAddress(u, "files.pythonhosted.org") && strings.HasPrefix(u.Path, "/packages/") &&
		path.Clean(u.Path) == u.Path && path.Base(u.Path) == wheel.Filename
}

func (d *Downloader) downloadPythonWheel(ctx context.Context, name, version string) ([]byte, string, string, error) {
	id := pythonDependencyID(strings.TrimSpace(name))
	version = strings.TrimSpace(version)
	if id == "" || !pythonDistributionVer.MatchString(version) {
		return nil, "", "", errors.New("请填写 PyPI 发行包名和明确版本号")
	}
	ctx, cancel := context.WithTimeout(ctx, 120*time.Second)
	defer cancel()
	endpoint := "https://pypi.org/pypi/" + id + "/" + url.PathEscape(version) + "/json"
	raw, err := d.fetchPythonPyPI(ctx, endpoint, "pypi.org", 2<<20)
	if err != nil {
		return nil, "", "", err
	}
	var release struct {
		Info struct {
			Name    string `json:"name"`
			Version string `json:"version"`
		} `json:"info"`
		Wheels []pythonPyPIWheel `json:"urls"`
	}
	if err := json.Unmarshal(raw, &release); err != nil || pythonDependencyID(release.Info.Name) != id ||
		!strings.EqualFold(release.Info.Version, version) {
		return nil, "", "", errors.New("PyPI 依赖版本信息无效")
	}
	var selected pythonPyPIWheel
	for _, wheel := range release.Wheels {
		if wheel.usable(id, release.Info.Version) && (selected.Filename == "" || wheel.Filename < selected.Filename) {
			selected = wheel
		}
	}
	if selected.Filename == "" {
		return nil, "", "", errPythonPyPINoWheel
	}
	data, err := d.fetchPythonPyPI(ctx, selected.URL, "files.pythonhosted.org", selected.Size)
	if err != nil {
		return nil, "", "", err
	}
	if len(data) != selected.Size {
		return nil, "", "", errPythonWheelIntegrity
	}
	return data, selected.Filename, selected.Digests.SHA256, nil
}
