package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

var errPythonScript = errors.New("Python 站源文件或清单无效，请重新导入")

func pythonScriptVersion(script []byte) string {
	return fmt.Sprintf("1.0.0+%x", sha256.Sum256(script))[:18]
}

var pythonURLPattern = regexp.MustCompile(`(?i)\b(https?://(?:\[[a-f0-9:.]+\]|[a-z0-9][a-z0-9.-]*)(?::[0-9]{1,5})?)(?:[/?#"'\\\s<>]|$)`)

var pythonGlobalIPv6 = netip.MustParsePrefix("2000::/3")
var pythonReservedNetworks = []netip.Prefix{
	netip.MustParsePrefix("192.88.99.0/24"),
	netip.MustParsePrefix("2001::/23"),
	netip.MustParsePrefix("3fff::/20"),
}

func pythonPublicEndpoint(u *url.URL) string {
	if u == nil || u.Scheme != "http" && u.Scheme != "https" || u.User != nil || u.Host == "" || strings.HasSuffix(u.Host, ":") {
		return ""
	}
	host, port := u.Hostname(), u.Port()
	if port != "" {
		n, err := strconv.ParseUint(port, 10, 16)
		if err != nil || n == 0 || len(port) > 5 {
			return ""
		}
		port = strconv.FormatUint(n, 10)
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		if validatePublicAddr(ip) != nil || ip.Is6() != strings.HasPrefix(u.Host, "[") || ip.Is6() && !pythonGlobalIPv6.Contains(ip) {
			return ""
		}
		for _, prefix := range pythonReservedNetworks {
			if prefix.Contains(ip) {
				return ""
			}
		}
		host = ip.String()
	} else {
		if strings.ContainsAny(u.Host, "[]") {
			return ""
		}
		host, err = normalizeDynamicHost(host)
		if err != nil {
			return ""
		}
	}
	if !isStandardPort(u.Scheme, port) {
		return net.JoinHostPort(host, port)
	}
	return host
}

func pythonEndpoint(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	return pythonPublicEndpoint(u)
}

func extractPythonHosts(script []byte) []string {
	var hosts []string
	seen := make(map[string]bool)
	code := strings.ReplaceAll(string(script), `\/`, "/")
	for _, match := range pythonURLPattern.FindAllStringSubmatch(code, -1) {
		endpoint := pythonEndpoint(match[1])
		if endpoint != "" && !seen[endpoint] {
			hosts = append(hosts, endpoint)
			seen[endpoint] = true
		}
	}
	return hosts
}

type pythonEndpointKey struct{}

func (p *jsProvider) pythonRequestContext(ctx context.Context, u *url.URL) (context.Context, bool) {
	endpoint := pythonPublicEndpoint(u)
	if endpoint == "" || !slices.Contains(p.module.manifest.Hosts, endpoint) {
		return ctx, false
	}
	return context.WithValue(withPublicNetworkOnly(ctx), pythonEndpointKey{}, endpoint), true
}

func declaredPythonIP(request *http.Request) bool {
	endpoint, _ := request.Context().Value(pythonEndpointKey{}).(string)
	if endpoint == "" || endpoint != pythonPublicEndpoint(request.URL) {
		return false
	}
	_, err := netip.ParseAddr(request.URL.Hostname())
	return err == nil
}

func pythonManifest(name string, script []byte, search bool) ModuleManifest {
	return pythonMetadata(name, pythonScriptVersion(script), extractPythonHosts(script), search)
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
	if strings.TrimSpace(saved.Name) == "" || len(saved.Name) > 256 || strings.ContainsAny(saved.Name, "\x00\n\r") {
		return manifest, nil, errPythonScript
	}
	if saved.PythonSHA256 != "" {
		if !moduleIDPattern.MatchString(saved.ID) || !moduleIndexVersion.MatchString(saved.Version) || !moduleIndexHash.MatchString(saved.PythonSHA256) {
			return manifest, nil, errPythonScript
		}
		manifest.ID, manifest.PythonSHA256 = saved.ID, saved.PythonSHA256
	} else if saved.ID != manifest.ID || len(saved.Version) != 18 || !strings.HasPrefix(saved.Version, "1.0.0+") {
		return manifest, nil, errPythonScript
	}
	if validPythonRequirements(saved.PythonRequires) {
		manifest.PythonRequires = saved.PythonRequires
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
		!slices.Equal(manifest.Hosts, extractPythonHosts(code)) {
		return errPythonScript
	}
	if manifest.PythonSHA256 == "" && manifest.Version != pythonScriptVersion(code) ||
		manifest.PythonSHA256 != "" && !verifyModuleDigest(code, manifest.PythonSHA256) {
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
	ctx, finish := engine.downloader.timePythonImport(ctx)
	defer finish()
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
	markPythonImport(ctx, "read")
	if err != nil {
		return nativeModuleInfo{}, err
	}
	return engine.stagePythonScript(ctx, script, strings.TrimSuffix(filepath.Base(filename), filepath.Ext(filename)), nil)
}

func (engine *nativeEngine) stagePythonScript(ctx context.Context, script []byte, fallbackName string, entry *moduleIndexEntry) (nativeModuleInfo, error) {
	script = bytes.TrimPrefix(script, []byte("\xef\xbb\xbf"))
	if len(script) == 0 || !utf8.Valid(script) || bytes.IndexByte(script, 0) != -1 {
		return nativeModuleInfo{}, errors.New("请选择 UTF-8 编码的 Python 脚本")
	}
	preview, err := engine.downloader.previewPython(ctx, script)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	name := strings.TrimSpace(preview.Name)
	if name == "" {
		name = strings.TrimSpace(fallbackName)
	}
	if name == "" || len(name) > 256 || strings.ContainsAny(name, "\x00\n\r") {
		return nativeModuleInfo{}, errors.New("Python 站源名称无效")
	}
	manifest := pythonManifest(name, script, preview.Search)
	manifest.PythonRequires = preview.Requirements
	if entry != nil {
		manifest.ID, manifest.Version = entry.ID, entry.Version
		manifest.PythonSHA256 = fmt.Sprintf("%x", sha256.Sum256(script))
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	packed, err := zipModuleEntry(raw, script, pythonEntry)
	markPythonImport(ctx, "pack")
	if err != nil {
		return nativeModuleInfo{}, err
	}
	check := engine.downloader.pythonImportInventory(ctx).check(preview.Requirements)
	markPythonImport(ctx, "inventory")
	if err := ctx.Err(); err != nil {
		return nativeModuleInfo{}, err
	}
	info, err := engine.stageValidatedModule(packed, manifest)
	markPythonImport(ctx, "stage")
	if err != nil {
		return nativeModuleInfo{}, err
	}
	if err := ctx.Err(); err != nil {
		_ = engine.discardModulePackages([]string{info.Token})
		return nativeModuleInfo{}, err
	}
	info.PythonCheck = check
	return info, nil
}

type pythonRequest struct {
	URL        string            `json:"url"`
	Method     string            `json:"method"`
	Headers    map[string]string `json:"headers"`
	Body       string            `json:"body"`
	BodyBase64 string            `json:"bodyBase64"`
	Timeout    float64           `json:"timeout"`
	Redirects  bool              `json:"redirects"`
}

func (p *jsProvider) pythonFetch(ctx context.Context, req pythonRequest) map[string]any {
	u, err := url.Parse(req.URL)
	ctx, allowed := p.pythonRequestContext(ctx, u)
	if err != nil || !allowed {
		return map[string]any{"error": "站源未声明该公网地址或端口"}
	}
	switch req.Method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut, http.MethodDelete:
	default:
		return map[string]any{"error": "请求方式不受支持"}
	}
	body := moduleBody(req.Body)
	if req.BodyBase64 != "" {
		body, err = base64.StdEncoding.DecodeString(req.BodyBase64)
		if err != nil || req.Body != "" {
			return map[string]any{"error": "Python 请求体无效"}
		}
	}
	if req.Timeout <= 0 {
		req.Timeout = 1
	}
	headers := make(map[string]string)
	for key, value := range req.Headers {
		switch http.CanonicalHeaderKey(key) {
		case "Host", "Connection", "Transfer-Encoding", "Content-Length", "Accept-Encoding", "Proxy-Authorization":
			continue
		}
		headers[key] = value
	}
	if timing, _ := ctx.Value(pythonDiscoveryKey{}).(*pythonDiscoveryTiming); timing != nil {
		timing.finishStartup()
		req.Timeout = min(req.Timeout, timing.requestTimeout.Seconds())
		started := time.Now()
		timing.requests++
		defer func() { timing.network += time.Since(started) }()
	}
	response, err := p.host.Fetch(ctx, HTTPRequest{
		Label: p.module.manifest.Name, Method: req.Method, URL: req.URL,
		Body: body, Header: headers, PublicNetworkOnly: true,
		Timeout: max(time.Millisecond, time.Duration(min(req.Timeout, 30)*float64(time.Second))), Limit: 2 << 20,
		AnyStatus: true, NoRedirect: !req.Redirects, FollowRedirects: req.Redirects,
		ValidateRedirect: func(next *http.Request, via []*http.Request) error {
			if next == nil || len(via) >= 5 {
				return errors.New("Python 站源重定向无效")
			}
			ctx, ok := p.pythonRequestContext(next.Context(), next.URL)
			if !ok {
				return errors.New("Python 站源重定向地址未声明")
			}
			*next = *next.WithContext(ctx)
			return nil
		},
	})
	if err != nil {
		var timeout net.Error
		return map[string]any{"error": err.Error(), "timeout": errors.As(err, &timeout) && timeout.Timeout()}
	}
	reply := map[string]any{"status": response.Status, "url": response.URL, "headers": response.Header}
	kind := strings.ToLower(http.Header(response.Header).Get("Content-Type"))
	if !utf8.Valid(response.Body) || strings.HasPrefix(kind, "image/") || strings.HasPrefix(kind, "video/") || strings.HasPrefix(kind, "audio/") || strings.HasPrefix(kind, "application/octet-stream") {
		reply["bodyBase64"] = base64.StdEncoding.EncodeToString(response.Body)
	} else {
		reply["text"] = string(response.Body)
	}
	return reply
}

func validateSpiderCover(drama *Drama) {
	if cover, ok := drama.Cover.(string); !ok || pythonEndpoint(cover) == "" {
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
	return play.resolveRange(ctx, start, len(play.routes))
}

func (play pythonPlayback) resolveRange(ctx context.Context, start, end int) (ProviderMedia, error) {
	if err := play.owner.module.loadError(); err != nil {
		return ProviderMedia{}, err
	}
	last := errors.New("该集没有其他可用的播放线路")
	for i := max(0, start); i < min(end, len(play.routes)); i++ {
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
	revision := d.python.dependencyRevision.Load()
	if err := d.callPython(ctx, p, nil, method, args, result); err != nil {
		if diagnostic := pythonErrorDiagnostic(err); diagnostic != nil && revision == d.python.dependencyRevision.Load() &&
			diagnostic.isSourceIssue() && d.cacheScope(ctx, p.module.manifest.ID) == nativeCacheDisk {
			issue := *diagnostic
			issue.revision = revision
			p.module.pythonIssue.Store(&issue)
		}
		return err
	}
	switch value := result.(type) {
	case *jsMedia:
		if pythonEndpoint(value.URL) == "" {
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
