package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"time"
	"unicode/utf8"
)

var errPythonScript = errors.New("Python 站源文件或清单无效，请重新导入")

func pythonScriptVersion(script []byte) string {
	return fmt.Sprintf("1.0.0+%x", sha256.Sum256(script))[:18]
}

func pythonManifest(name string, script []byte, search bool) ModuleManifest {
	return pythonMetadata(name, pythonScriptVersion(script), extractDiscoveredHosts(script, "text/plain", false), search)
}

func pythonMetadata(name, version string, hosts []string, search bool) ModuleManifest {
	adult := true
	manifest := ModuleManifest{
		ID: fmt.Sprintf("py_%x", sha256.Sum256([]byte(name)))[:23], Name: name,
		Version: version,
		Runtime: moduleRuntimePython, API: moduleAPIVersion, Adult: &adult,
		Description:       "Python Spider · 仅支持部分接口，仅安装可信来源的脚本。",
		Hosts:             hosts,
		AllowEmptyCatalog: true, KeepDetailEpisodes: true,
	}
	if search {
		manifest.Capabilities = []string{"search"}
	}
	return manifest
}

func parsePythonManifest(saved ModuleManifest) (ModuleManifest, map[reflect.Type]bool, error) {
	search := len(saved.Capabilities) == 1 && saved.Capabilities[0] == "search"
	manifest := pythonMetadata(saved.Name, saved.Version, saved.Hosts, search)
	if strings.TrimSpace(saved.Name) == "" || len(saved.Name) > 256 || strings.ContainsAny(saved.Name, "\x00\n\r") ||
		saved.ID != manifest.ID || len(saved.Version) != 18 || !strings.HasPrefix(saved.Version, "1.0.0+") {
		return manifest, nil, errPythonScript
	}
	var capabilities map[reflect.Type]bool
	if search {
		capabilities = map[reflect.Type]bool{}
		for _, capability := range moduleCapabilityTypes["search"] {
			capabilities[capability] = true
		}
	}
	return manifest, capabilities, nil
}

func verifyPythonScript(manifest ModuleManifest, code []byte) error {
	if len(code) == 0 || len(code) > pythonScriptLimit || !utf8.Valid(code) || bytes.IndexByte(code, 0) != -1 ||
		manifest.Version != pythonScriptVersion(code) || !slices.Equal(manifest.Hosts, extractDiscoveredHosts(code, "text/plain", false)) {
		return errPythonScript
	}
	return nil
}

func (module *jsModule) readPythonScript() ([]byte, error) {
	file, err := os.Open(filepath.Join(module.directory, pythonEntry))
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if module.entryInfo == nil || !os.SameFile(module.entryInfo, info) ||
		info.Size() != module.entryInfo.Size() || !info.ModTime().Equal(module.entryInfo.ModTime()) {
		return nil, errors.New("站源模块已更换，请重试")
	}
	code, err := readLimitedBody(file, pythonScriptLimit)
	if err != nil {
		return nil, err
	}
	return code, verifyPythonScript(module.manifest, code)
}

func (engine *nativeEngine) preparePythonModule(ctx context.Context, file, filename string) (nativeModuleInfo, error) {
	if filename == "" {
		filename = filepath.Base(file)
	}
	if !strings.EqualFold(filepath.Ext(filename), ".py") {
		return nativeModuleInfo{}, errors.New("请选择 .py 站源文件")
	}
	handle, err := os.Open(file)
	if err != nil {
		return nativeModuleInfo{}, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	info, err := handle.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nativeModuleInfo{}, errors.New("请选择常规 Python 文件")
	}
	script, err := readLimitedBody(handle, pythonScriptLimit)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	script = bytes.TrimPrefix(script, []byte("\xef\xbb\xbf"))
	if len(script) == 0 || !utf8.Valid(script) || bytes.IndexByte(script, 0) != -1 {
		return nativeModuleInfo{}, errors.New("请选择 UTF-8 编码的 Python 脚本")
	}
	var preview struct {
		Name   string `json:"name"`
		Search bool   `json:"search"`
	}
	if err := engine.downloader.callPython(ctx, nil, script, "inspect", nil, &preview); err != nil {
		return nativeModuleInfo{}, err
	}
	name := strings.TrimSpace(preview.Name)
	if name == "" {
		name = strings.TrimSpace(strings.TrimSuffix(filepath.Base(filename), filepath.Ext(filename)))
	}
	if name == "" || len(name) > 256 || strings.ContainsAny(name, "\x00\n\r") {
		return nativeModuleInfo{}, errors.New("Python 站源名称无效")
	}
	manifest := pythonManifest(name, script, preview.Search)
	if err := moduleConflict(manifest); err != nil {
		return nativeModuleInfo{}, err
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	packed, err := zipModuleFiles(raw, script)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	folder, err := engine.modulePackageStageDir()
	if err != nil {
		return nativeModuleInfo{}, err
	}
	return engine.stageModulePackage(folder, packed, manifest)
}

type pythonRequest struct {
	URL       string            `json:"url"`
	Method    string            `json:"method"`
	Headers   map[string]string `json:"headers"`
	Body      string            `json:"body"`
	Timeout   int               `json:"timeout"`
	Redirects bool              `json:"redirects"`
}

func (p *jsProvider) pythonFetch(ctx context.Context, req pythonRequest) map[string]any {
	u, err := url.Parse(req.URL)
	if err != nil || !IsProviderHTTPMediaURL(req.URL) || !p.module.allowsStaticHost(u.Hostname()) || !isStandardPort(u.Scheme, u.Port()) || (req.Method != "GET" && req.Method != "POST") {
		return map[string]any{"error": "站源未声明该公网域名或请求方式不受支持"}
	}
	headers := make(map[string]string)
	for key, value := range req.Headers {
		switch http.CanonicalHeaderKey(key) {
		case "Host", "Connection", "Transfer-Encoding", "Content-Length", "Accept-Encoding", "Proxy-Authorization":
			continue
		}
		headers[key] = value
	}
	response, err := p.host.Fetch(ctx, HTTPRequest{
		Label: p.module.manifest.Name, Method: req.Method, URL: req.URL,
		Body: moduleBody(req.Body), Header: headers, PublicNetworkOnly: true,
		Timeout: time.Duration(min(max(req.Timeout, 1), 30)) * time.Second, Limit: 2 << 20,
		AnyStatus: true, NoRedirect: !req.Redirects, FollowRedirects: req.Redirects,
		ValidateRedirect: func(next *http.Request, via []*http.Request) error {
			if len(via) >= 5 || next.URL.User != nil || !isStandardPort(next.URL.Scheme, next.URL.Port()) {
				return errors.New("Python 站源重定向无效")
			}
			return p.redirectValidator()(next, via)
		},
	})
	if err != nil {
		return map[string]any{"error": err.Error()}
	}
	return map[string]any{"status": response.Status, "text": string(response.Body), "url": response.URL, "headers": response.Header}
}

func validateSpiderCover(drama *Drama) {
	if cover, ok := drama.Cover.(string); !ok || extractDiscoveredHostFromURL("", cover, false) == "" {
		drama.Cover = nil
	}
}

type pythonRoute struct {
	Flag  string `json:"flag"`
	Token string `json:"token"`
}

type pythonEpisode struct {
	Backups []pythonRoute `json:"backups"`
}

type pythonPlayback struct {
	owner  *jsProvider
	key    string
	routes []pythonRoute
	index  int
}

func (p *jsProvider) pythonPlayback(task Task) pythonPlayback {
	_, key, _ := SplitProviderDramaID(task.DramaID)
	chapter := task.Chapter
	routes := []pythonRoute{{Flag: chapter.PageURL, Token: chapter.VideoURL}}
	if chapter.Python != nil {
		routes = append(routes, chapter.Python.Backups...)
	}
	return pythonPlayback{owner: p, key: key, routes: routes}
}

func (play pythonPlayback) resolve(ctx context.Context, start int) (ProviderMedia, error) {
	if err := play.owner.module.loadError(); err != nil {
		return ProviderMedia{}, err
	}
	last := errors.New("该集没有其他可用的播放线路")
	for i := start; i < len(play.routes); i++ {
		if err := ctx.Err(); err != nil {
			return ProviderMedia{}, err
		}
		route := play.routes[i]
		var result jsMedia
		if err := play.owner.call(ctx, "resolveMedia", &result, play.key, route.Flag, route.Token); err != nil {
			if errors.Is(err, errPythonMissing) || errors.Is(err, errModuleLoad) {
				return ProviderMedia{}, err
			}
			last = err
			continue
		}
		media := result.providerMedia()
		if credentials := media.Credentials; credentials != nil {
			if origin, err := url.Parse(credentials.Origin); err == nil && IsProviderHTTPMediaURL(credentials.Origin) {
				credentials.requestOrigin = ProviderMediaOrigin(origin)
			}
			address, _ := url.Parse(media.URL)
			credentials.Origin = ProviderMediaOrigin(address)
		}
		play.index = i
		media.python = &play
		return media, nil
	}
	return ProviderMedia{}, last
}

func (p *jsProvider) callSpider(ctx context.Context, method string, result any, args []any) error {
	d, ok := p.host.(*Downloader)
	if !ok {
		return errPythonMissing
	}
	if err := d.callPython(ctx, p, nil, method, args, result); err != nil {
		return err
	}
	switch value := result.(type) {
	case *jsMedia:
		if extractDiscoveredHostFromURL("", value.URL, false) == "" {
			return errors.New("Python 站源未返回可直连的公网播放地址")
		}
	case *jsDetail:
		validateSpiderCover(&value.Drama)
	case *jsDramaPage:
		for i := range value.Items {
			validateSpiderCover(&value.Items[i])
		}
	}
	return nil
}
