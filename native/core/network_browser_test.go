package core

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func TestBrowserFingerprintFollowsLoadedModules(t *testing.T) {
	data := t.TempDir()
	directory := filepath.Join(data, moduleDirectory, "fingerprinttest")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	manifest := `{"id":"fingerprinttest","name":"指纹测试","version":"1.0.0","runtime":"js","api":1,"adult":false,
"hosts":["fp.example.invalid","www.fp.example.invalid"],"aliases":["www.fp.example.invalid"],
"baseUrl":"https://fp.example.invalid","browserFingerprint":true}`
	if err := os.WriteFile(filepath.Join(directory, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleEntry), []byte(`module.exports = {};`), 0o600); err != nil {
		t.Fatal(err)
	}
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	defer Unregister("fingerprinttest")
	transport := engine.downloader.client.Transport.(*huangguoBrowserTransport)
	for _, host := range []string{"fp.example.invalid", "www.fp.example.invalid", "fp.example.invalid:443"} {
		if source := transport.source(&url.URL{Scheme: "https", Host: host}); source != "fingerprinttest" {
			t.Fatalf("%s 未走浏览器指纹，得到 %q", host, source)
		}
	}
	if source := transport.source(&url.URL{Scheme: "https", Host: "other.example.invalid"}); source != "" {
		t.Fatalf("未声明的域名走了浏览器指纹：%q", source)
	}
	Unregister("fingerprinttest")
	if source := transport.source(&url.URL{Scheme: "https", Host: "fp.example.invalid"}); source != "" {
		t.Fatalf("卸载后的模块仍走浏览器指纹：%q", source)
	}
}

func TestBrowserCookieJarSharedAcrossIsolatedClientsAndReset(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/login" {
			http.SetCookie(writer, &http.Cookie{Name: "session", Value: "verified", Path: "/"})
			return
		}
		if cookie, err := request.Cookie("session"); err == nil {
			_, _ = io.WriteString(writer, cookie.Value)
		}
	}))
	defer server.Close()
	address, err := url.Parse(server.URL)
	if err != nil {
		t.Fatal(err)
	}
	descriptor := SourceDescriptor{ID: "shared-cookie-test", BrowserFingerprint: true,
		BaseURL: server.URL, Aliases: []string{address.Host}}
	Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
	t.Cleanup(func() { Unregister(descriptor.ID) })

	d := &Downloader{cfg: DefaultConfig(), proxyRouter: &proxyRouter{}}
	d.client = d.newNetworkClient(nil)
	resolver := d.client.Transport.(*huangguoBrowserTransport).base.(*cdnTransport).resolver
	d.coverClient = d.newNetworkClient(resolver)
	d.backgroundClient = d.newNetworkClient(resolver)
	front := d.client.Transport.(*huangguoBrowserTransport)
	cover := d.coverClient.Transport.(*huangguoBrowserTransport)
	background := d.backgroundClient.Transport.(*huangguoBrowserTransport)
	if front.base == cover.base || front.base == background.base || cover.base == background.base {
		t.Fatal("前台、封面与后台连接池未保持隔离")
	}
	request := func(client *http.Client, path string) string {
		t.Helper()
		response, err := client.Get(server.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		body, err := io.ReadAll(response.Body)
		if err != nil {
			t.Fatal(err)
		}
		return string(body)
	}
	request(d.client, "/login")
	for _, client := range []*http.Client{d.coverClient, d.backgroundClient} {
		if got := request(client, "/cookie"); got != "verified" {
			t.Fatalf("隔离客户端未复用前台 Cookie：%q", got)
		}
	}
	d.resetNetwork()
	for _, client := range []*http.Client{d.client, d.coverClient, d.backgroundClient} {
		if got := request(client, "/cookie"); got != "" {
			t.Fatalf("resetNetwork 后仍保留 Cookie：%q", got)
		}
	}
}
