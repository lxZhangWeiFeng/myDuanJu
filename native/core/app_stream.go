package core

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const streamCopyBufferSize = 64 << 10

var streamCopyBufferPool = sync.Pool{
	New: func() any { return new([streamCopyBufferSize]byte) },
}

type streamWriterOnly struct{ io.Writer }
type streamReaderOnly struct{ io.Reader }

func getStreamCopyBuffer() *[streamCopyBufferSize]byte {
	return streamCopyBufferPool.Get().(*[streamCopyBufferSize]byte)
}

func putStreamCopyBuffer(buf *[streamCopyBufferSize]byte) {
	streamCopyBufferPool.Put(buf)
}

type nativeStreamAsset struct {
	kind        string
	address     string
	localFile   string
	data        []byte
	contentType string
	total       int64
	etag        string
	modified    string
}

type nativeStreamSession struct {
	origin       string
	credentials  *MediaCredentials
	source       string
	mu           sync.Mutex
	assets       map[string]nativeStreamAsset
	referer      string
	key          []byte
	ctx          context.Context
	cancel       context.CancelFunc
	lastUsed     time.Time
	protected    bool
	diagnosticID string
	cencKey      []byte
	cencAuto     bool
	cencMu       sync.Mutex
	cenc         *cencLayout
}

type nativeStreamServer struct {
	telegram           *telegramManager
	mu                 sync.Mutex
	listenerMu         sync.Mutex
	lanMu              sync.Mutex
	downloader         *Downloader
	address            string
	sessions           map[string]*nativeStreamSession
	server             *http.Server
	loopbackVerifiedAt time.Time
	lan                *http.Server
	lanPort            int
	lanListen          string
}

func (stream *nativeStreamServer) ensureLAN(ctx context.Context) error {
	stream.lanMu.Lock()
	defer stream.lanMu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	host, _, _ := net.SplitHostPort(stream.lanListen)
	if stream.lan != nil {
		probeHost := host
		if probeHost == "" || probeHost == "0.0.0.0" {
			probeHost = "127.0.0.1"
		}
		dialer := net.Dialer{Timeout: 500 * time.Millisecond}
		conn, err := dialer.DialContext(ctx, "tcp4", net.JoinHostPort(probeHost, strconv.Itoa(stream.lanPort)))
		if conn != nil {
			_ = conn.Close()
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err == nil {
			return nil
		}
		_ = stream.lan.Close()
		stream.lan = nil
	}
	listen := stream.lanListen
	if stream.lanPort > 0 {
		listen = net.JoinHostPort(host, strconv.Itoa(stream.lanPort))
	}
	listener, err := net.Listen("tcp4", listen)
	if err != nil && stream.lanPort > 0 {
		listener, err = net.Listen("tcp4", net.JoinHostPort(host, "0"))
	}
	if err != nil {
		return fmt.Errorf("无法开启局域网投屏服务：%w", err)
	}
	stream.lan = &http.Server{Handler: http.HandlerFunc(stream.nativeServe), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 90 * time.Second, MaxHeaderBytes: 16384}
	stream.lanPort = listener.Addr().(*net.TCPAddr).Port
	go func(server *http.Server) { _ = server.Serve(listener) }(stream.lan)
	return nil
}

func (stream *nativeStreamServer) lanOriginContext(ctx context.Context, device string) (string, bool, error) {
	if _, _, err := net.SplitHostPort(device); err != nil {
		device = net.JoinHostPort(device, "80")
	}
	dialer := net.Dialer{Timeout: time.Second}
	probe, err := dialer.DialContext(ctx, "udp4", device)
	if err != nil {
		return "", false, fmt.Errorf("无法确定本机在局域网中的地址：%w", err)
	}
	ip := probe.LocalAddr().(*net.UDPAddr).IP
	_ = probe.Close()
	interfaces, interfacesErr := castNetworkInterfaces()
	warning := castVPNWarning(ip, interfaces, interfacesErr)
	if err := stream.ensureLAN(ctx); err != nil {
		return "", warning, err
	}
	stream.lanMu.Lock()
	port := stream.lanPort
	stream.lanMu.Unlock()
	return "http://" + net.JoinHostPort(ip.String(), strconv.Itoa(port)), warning, nil
}

func (stream *nativeStreamServer) lanOrigin(device string) (string, error) {
	origin, _, err := stream.lanOriginContext(context.Background(), device)
	return origin, err
}

func (stream *nativeStreamServer) currentLANPort() int {
	stream.lanMu.Lock()
	defer stream.lanMu.Unlock()
	if stream.lan == nil {
		return 0
	}
	return stream.lanPort
}

func (stream *nativeStreamServer) lanClose() {
	stream.lanMu.Lock()
	defer stream.lanMu.Unlock()
	if stream.lan != nil {
		_ = stream.lan.Close()
		stream.lan = nil
	}
}

func (session *nativeStreamSession) lanPlaylist(request *http.Request, body string) string {
	if origin := "http://" + request.Host; origin != session.origin {
		return strings.ReplaceAll(body, session.origin+"/", origin+"/")
	}
	return body
}

func (stream *nativeStreamServer) nativeRequest(request *http.Request) (*http.Response, error) {
	client := *stream.downloader.client
	client.Timeout = 0
	info, _ := request.Context().Value(nativeStreamDiagnosticKey{}).(nativeStreamDiagnostic)
	response, err := stream.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		stream.nativeLogError(info, "upstream_error", request.URL.String(), err, "")
		return response, err
	}
	address := request.URL.String()
	if response.Request != nil && response.Request.URL != nil {
		address = response.Request.URL.String()
	}
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		stream.nativeLog(info, "upstream_status", address, "", response.StatusCode, response.Header.Get("Content-Type"))
	}
	response.Body = &nativeDiagnosticBody{ReadCloser: response.Body, stream: stream, info: info, address: address}
	return response, nil
}

var nativePlaylistURI = regexp.MustCompile(`URI="([^"]+)"`)

func newNativeStreamServer(d *Downloader) (*nativeStreamServer, error) {
	stream := &nativeStreamServer{downloader: d, lanListen: ":0", sessions: map[string]*nativeStreamSession{}}
	if err := stream.startLoopback(); err != nil {
		return nil, err
	}
	return stream, nil
}

// startLoopback requires listenerMu once the stream has been published.
func (stream *nativeStreamServer) startLoopback() error {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		recordStreamListener(stream.downloader, "listen_failed", 0, err)
		return errors.New("无法初始化本机播放器")
	}
	server := &http.Server{Handler: http.HandlerFunc(stream.nativeServe), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	previous := stream.server
	stream.server = server
	stream.address = "http://" + listener.Addr().String()
	stream.loopbackVerifiedAt = time.Now()
	port := listener.Addr().(*net.TCPAddr).Port
	recordStreamListener(stream.downloader, "listen_started", port, nil)
	go func() {
		err := server.Serve(listener)
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			stream.listenerMu.Lock()
			if stream.server == server {
				stream.server = nil
				stream.loopbackVerifiedAt = time.Time{}
			}
			stream.listenerMu.Unlock()
		}
		recordStreamListener(stream.downloader, "listen_exited", port, err)
	}()
	if previous != nil {
		_ = previous.Close()
	}
	return nil
}

func (stream *nativeStreamServer) ensureLoopback(ctx context.Context) error {
	stream.listenerMu.Lock()
	defer stream.listenerMu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	now := time.Now()
	wall := now.Round(0).Sub(stream.loopbackVerifiedAt.Round(0))
	if stream.server != nil && time.Since(stream.loopbackVerifiedAt) < 5*time.Second && wall >= 0 && wall < 5*time.Second {
		return nil
	}
	// iOS can defunct a suspended app's listener without closing its descriptor.
	dialer := net.Dialer{Timeout: 500 * time.Millisecond}
	conn, err := dialer.DialContext(ctx, "tcp4", strings.TrimPrefix(stream.address, "http://"))
	if conn != nil {
		_ = conn.Close()
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err == nil {
		stream.loopbackVerifiedAt = time.Now()
		return nil
	}
	_, portText, _ := net.SplitHostPort(strings.TrimPrefix(stream.address, "http://"))
	port, _ := strconv.Atoi(portText)
	recordStreamListener(stream.downloader, "listen_probe_failed", port, err)
	return stream.startLoopback()
}

func (stream *nativeStreamServer) invalidateLoopbackHealth() {
	stream.listenerMu.Lock()
	stream.loopbackVerifiedAt = time.Time{}
	stream.listenerMu.Unlock()
}

func recordStreamListener(d *Downloader, event string, port int, err error) {
	level := "info"
	message := fmt.Sprintf("port=%d", port)
	switch {
	case errors.Is(err, http.ErrServerClosed):
		message += " reason=server_closed"
	case err != nil:
		level = "warning"
		message += " reason=" + nativeStreamError(err)
		var errno syscall.Errno
		if errors.As(err, &errno) {
			message += fmt.Sprintf(" errno=%d", errno)
		}
	}
	d.recordDiagnostic(diagnosticEvent{
		Event: "stream." + event, Level: level, Host: "127.0.0.1", Message: message,
	})
}

func (stream *nativeStreamServer) nativeRegisterSession(token string, session *nativeStreamSession) {
	stream.mu.Lock()
	for id, old := range stream.sessions {
		if !old.protected && time.Since(old.lastUsed) > 10*time.Minute {
			stream.nativeCancel(old, "idle_expired")
			delete(stream.sessions, id)
		}
	}
	if len(stream.sessions) >= 8 {
		oldest := ""
		for id, old := range stream.sessions {
			if old.protected {
				continue
			}
			if oldest == "" || old.lastUsed.Before(stream.sessions[oldest].lastUsed) {
				oldest = id
			}
		}
		if oldest != "" {
			stream.nativeCancel(stream.sessions[oldest], "capacity_eviction")
			delete(stream.sessions, oldest)
		}
	}
	stream.sessions[token] = session
	stream.mu.Unlock()
}

func (stream *nativeStreamServer) nativeOpen(source string, media ProviderMedia, protected ...bool) (string, string) {
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		panic(err)
	}
	token := hex.EncodeToString(tokenBytes)
	ctx, cancel := context.WithCancel(providerMediaContext(context.Background(), media.Credentials))
	stream.listenerMu.Lock()
	origin := stream.address
	stream.listenerMu.Unlock()
	session := &nativeStreamSession{origin: origin, assets: map[string]nativeStreamAsset{}, referer: media.Referer, key: media.HLSKey, cencKey: append([]byte(nil), media.CENCKey...), ctx: ctx, cancel: cancel, lastUsed: time.Now(), protected: len(protected) > 0 && protected[0], credentials: media.Credentials, source: source, diagnosticID: nativeStreamID(token)}
	stream.nativeRegisterSession(token, session)
	entry := nativeStreamAsset{kind: "media", address: media.URL, contentType: "video/mp4"}
	parsedURL, parseErr := url.Parse(media.URL)
	if parseErr == nil {
		entry.contentType, _ = castMediaType(media.URL, "")
	}
	isHLS := media.Playlist != "" || (parseErr == nil && strings.HasSuffix(strings.ToLower(parsedURL.Path), ".m3u8"))
	if isHLS {
		entry.contentType = "application/vnd.apple.mpegurl"
	}
	if media.Playlist != "" {
		entry.data = []byte(media.Playlist)
		entry.contentType = "application/vnd.apple.mpegurl"
	}
	if isHLS || strings.Contains(entry.contentType, "mpegurl") {
		entry.kind = "entry_playlist"
	}
	return stream.nativeAsset(token, session, entry), token
}

func (stream *nativeStreamServer) nativeOpenLocalFile(source, file string) (string, string) {
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		panic(err)
	}
	token := hex.EncodeToString(tokenBytes)
	ctx, cancel := context.WithCancel(context.Background())
	stream.listenerMu.Lock()
	origin := stream.address
	stream.listenerMu.Unlock()
	session := &nativeStreamSession{
		origin:       origin,
		assets:       map[string]nativeStreamAsset{},
		ctx:          ctx,
		cancel:       cancel,
		lastUsed:     time.Now(),
		protected:    true,
		source:       source,
		diagnosticID: nativeStreamID(token),
	}
	stream.nativeRegisterSession(token, session)
	contentType := "video/mp4"
	switch strings.ToLower(filepath.Ext(file)) {
	case ".m4a":
		contentType = "audio/mp4"
	case ".mp3":
		contentType = "audio/mpeg"
	case ".aac":
		contentType = "audio/aac"
	case ".flac":
		contentType = "audio/flac"
	case ".ogg":
		contentType = "audio/ogg"
	}
	asset := nativeStreamAsset{kind: "local_file", localFile: file, contentType: contentType}
	return stream.nativeAsset(token, session, asset), token
}

func (stream *nativeStreamServer) nativeCancel(session *nativeStreamSession, reason string) {
	if reason != "release" {
		stream.nativeLog(nativeStreamDiagnostic{session: session.diagnosticID, source: session.source}, "session_cancel", "", "reason="+reason, 0, "")
	}
	session.cancel()
}

func (stream *nativeStreamServer) nativeTouch(token string) {
	stream.mu.Lock()
	if session := stream.sessions[token]; session != nil {
		session.lastUsed = time.Now()
	}
	stream.mu.Unlock()
}

func (stream *nativeStreamServer) nativeRelease(token string) {
	stream.mu.Lock()
	if session := stream.sessions[token]; session != nil {
		stream.nativeCancel(session, "release")
		delete(stream.sessions, token)
	}
	stream.mu.Unlock()
}

func (stream *nativeStreamServer) nativeAsset(token string, session *nativeStreamSession, asset nativeStreamAsset) string {
	digest := sha256.Sum256([]byte(asset.address + "\x00" + asset.contentType))
	extension := ".ts"
	if parsed, err := url.Parse(asset.address); err == nil {
		switch candidate := strings.ToLower(path.Ext(parsed.Path)); candidate {
		case ".m3u8", ".ts", ".m4s", ".mp4", ".aac", ".m4a", ".mp3", ".flac", ".ogg", ".vtt", ".webvtt", ".key":
			extension = candidate
		}
	}
	switch asset.contentType {
	case "application/vnd.apple.mpegurl":
		extension = ".m3u8"
	case "application/octet-stream":
		extension = ".key"
	case "video/mp4":
		extension = ".mp4"
	case "audio/mp4":
		extension = ".m4a"
	case "audio/mpeg":
		extension = ".mp3"
	case "audio/aac":
		extension = ".aac"
	case "audio/flac":
		extension = ".flac"
	case "audio/ogg":
		extension = ".ogg"
	}
	id := hex.EncodeToString(digest[:12]) + extension
	session.mu.Lock()
	if previous, found := session.assets[id]; !found || len(previous.data) == 0 || len(asset.data) > 0 {
		session.assets[id] = asset
	}
	session.mu.Unlock()
	return session.origin + "/" + token + "/" + id
}

func (stream *nativeStreamServer) nativeRewrite(token string, session *nativeStreamSession, body, base string) (string, error) {
	if stream.downloader.filterHLSAdsEnabled() {
		body = FilterHLSAds(body, base)
	}
	var output []string
	nextPlaylist := false
	for _, line := range strings.Split(strings.ReplaceAll(body, "\r\n", "\n"), "\n") {
		text := strings.TrimSpace(line)
		rewrite := func(reference string, key bool, contentType string) string {
			if strings.HasPrefix(reference, "data:") {
				return reference
			}
			parsed, err := url.Parse(base)
			if err != nil {
				return ""
			}
			relative, err := url.Parse(reference)
			if err != nil {
				return ""
			}
			address := parsed.ResolveReference(relative).String()
			if !IsProviderHTTPMediaURL(address) {
				return ""
			}
			kind := "segment"
			switch contentType {
			case "application/vnd.apple.mpegurl":
				kind = "child_playlist"
			case "application/octet-stream":
				kind = "key"
			case "video/mp4":
				kind = "map"
			}
			asset := nativeStreamAsset{kind: kind, address: address, contentType: contentType}
			if key && len(session.key) == 16 {
				asset.data = append([]byte{}, session.key...)
				asset.contentType = "application/octet-stream"
			}
			return stream.nativeAsset(token, session, asset)
		}
		if text != "" && !strings.HasPrefix(text, "#") {
			contentType := ""
			if nextPlaylist {
				contentType = "application/vnd.apple.mpegurl"
			}
			line = rewrite(text, false, contentType)
			nextPlaylist = false
			if line == "" {
				return "", errors.New("播放列表中的媒体地址无效")
			}
		} else if strings.Contains(text, "URI=") {
			invalid := false
			line = nativePlaylistURI.ReplaceAllStringFunc(line, func(match string) string {
				reference := nativePlaylistURI.FindStringSubmatch(match)[1]
				key := strings.HasPrefix(text, "#EXT-X-KEY:") || strings.HasPrefix(text, "#EXT-X-SESSION-KEY:")
				contentType := ""
				switch {
				case key:
					contentType = "application/octet-stream"
				case strings.HasPrefix(text, "#EXT-X-MAP:"):
					contentType = "video/mp4"
				case strings.HasPrefix(text, "#EXT-X-MEDIA:"), strings.HasPrefix(text, "#EXT-X-I-FRAME-STREAM-INF:"), strings.HasPrefix(text, "#EXT-X-RENDITION-REPORT:"):
					contentType = "application/vnd.apple.mpegurl"
				}
				updated := rewrite(reference, key, contentType)
				if updated == "" {
					invalid = true
				}
				return "URI=\"" + updated + "\""
			})
			if invalid {
				return "", errors.New("播放列表中的附属地址无效")
			}
		}
		if strings.HasPrefix(text, "#EXT-X-STREAM-INF:") {
			nextPlaylist = true
		}
		output = append(output, line)
	}
	return strings.Join(output, "\n"), nil
}

func nativeVideoHasPlaylistHeader(reader *bufio.Reader) bool {
	const magic, bom = "#EXTM3U", "\ufeff"
	first, err := reader.Peek(1)
	if err != nil {
		return false
	}
	switch first[0] {
	case '#':
		header, _ := reader.Peek(len(magic))
		return bytes.HasPrefix(header, []byte(magic))
	case 0xef:
		header, _ := reader.Peek(len(bom) + len(magic))
		return bytes.HasPrefix(header, []byte(bom+magic))
	default:
		return false
	}
}

func (stream *nativeStreamServer) nativeServe(writer http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodGet && request.Method != http.MethodHead {
		writer.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if strings.HasPrefix(request.URL.Path, "/tg/") {
		if stream.telegram == nil {
			http.NotFound(writer, request)
			return
		}
		stream.telegram.media.serve(writer, request, strings.TrimPrefix(request.URL.Path, "/tg/"))
		return
	}
	parts := strings.Split(strings.Trim(request.URL.Path, "/"), "/")
	if len(parts) != 2 {
		http.NotFound(writer, request)
		return
	}
	stream.mu.Lock()
	session := stream.sessions[parts[0]]
	if session != nil {
		session.lastUsed = time.Now()
	}
	stream.mu.Unlock()
	if session == nil {
		http.Error(writer, "播放已结束", http.StatusGone)
		return
	}
	session.mu.Lock()
	asset, found := session.assets[parts[1]]
	session.mu.Unlock()
	info := nativeStreamDiagnostic{session: session.diagnosticID, asset: asset.kind, source: session.source}
	if !found {
		stream.nativeLog(info, "asset_missing", "", "", 0, "")
		http.NotFound(writer, request)
		return
	}
	ctx, cancel := context.WithCancel(providerMediaContext(withProxySource(request.Context(), session.source), session.credentials))
	defer cancel()
	ctx = context.WithValue(ctx, nativeStreamDiagnosticKey{}, info)
	stop := context.AfterFunc(session.ctx, cancel)
	defer stop()
	writer.Header().Set("Cache-Control", "no-store")
	if asset.kind != "key" && !strings.HasSuffix(strings.ToLower(request.URL.Path), ".vtt") && !strings.HasSuffix(strings.ToLower(request.URL.Path), ".webvtt") {
		writer.Header()["transferMode.dlna.org"] = []string{"Streaming"}
		writer.Header()["contentFeatures.dlna.org"] = []string{"DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"}
	}
	if asset.kind == "local_file" {
		file, err := os.Open(asset.localFile)
		if err != nil {
			http.NotFound(writer, request)
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() {
			http.NotFound(writer, request)
			return
		}
		contentType := asset.contentType
		if contentType == "" {
			contentType = "video/mp4"
		}
		writer.Header().Set("Content-Type", contentType)
		http.ServeContent(writer, request, filepath.Base(asset.localFile), info.ModTime(), file)
		return
	}
	if len(session.cencKey) > 0 && asset.kind == "media" && (session.cencAuto || request.URL.Query().Get("decrypt") == "1") {
		stream.nativeServeDecrypted(ctx, writer, request, session, asset)
		return
	}
	if len(asset.data) > 0 && asset.total > int64(len(asset.data)) {
		if stream.nativeServePrefix(ctx, writer, request, session, asset) {
			return
		}
		asset.data = nil
	}
	if len(asset.data) > 0 {
		if strings.Contains(asset.contentType, "mpegurl") {
			body, err := stream.nativeRewrite(parts[0], session, string(asset.data), asset.address)
			if err != nil {
				stream.nativeLog(info, "playlist_rewrite", asset.address, "kind="+nativePlaylistKind(string(asset.data))+" error="+nativeStreamError(err), 0, "")
				http.Error(writer, err.Error(), http.StatusBadGateway)
				return
			}
			writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			if request.Method == http.MethodGet {
				_, _ = io.WriteString(writer, session.lanPlaylist(request, body))
			}
		} else {
			writer.Header().Set("Content-Type", asset.contentType)
			if asset.etag != "" {
				writer.Header().Set("ETag", asset.etag)
			}
			http.ServeContent(writer, request, parts[1], time.Time{}, bytes.NewReader(asset.data))
		}
		return
	}
	upstream, err := http.NewRequestWithContext(ctx, request.Method, asset.address, nil)
	if err != nil {
		http.Error(writer, "媒体地址无效", http.StatusBadGateway)
		return
	}
	upstream.Header.Set("User-Agent", UserAgent)
	upstream.Header.Set("Referer", session.referer)
	for _, name := range []string{"Range", "If-Range"} {
		if value := request.Header.Get(name); value != "" {
			upstream.Header.Set(name, value)
		}
	}
	response, err := stream.nativeRequest(upstream)
	if err != nil {
		http.Error(writer, "读取媒体失败，请重试", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		body, _ := io.ReadAll(io.LimitReader(response.Body, 64<<10))
		err := stream.downloader.catalogResponseError(upstream, response, body)
		http.Error(writer, err.Error(), response.StatusCode)
		return
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	finalURL := upstream.URL
	if response.Request != nil && response.Request.URL != nil {
		finalURL = response.Request.URL
	}
	contentIsMP4 := strings.Contains(contentType, "video/mp4")
	playlist := strings.Contains(contentType, "mpegurl") ||
		(strings.HasSuffix(strings.ToLower(finalURL.Path), ".m3u8") && !contentIsMP4)
	videoResponse := strings.HasPrefix(contentType, "video/") && !strings.Contains(contentType, "mpegurl") &&
		!strings.HasSuffix(strings.ToLower(finalURL.Path), ".m3u8")
	reader := bufio.NewReader(response.Body)
	if request.Method == http.MethodGet {
		if videoResponse {
			playlist = nativeVideoHasPlaylistHeader(reader)
		} else {
			peek, _ := reader.Peek(512)
			bodyIsPlaylist := strings.HasPrefix(strings.TrimSpace(strings.TrimPrefix(string(peek), "\ufeff")), "#EXTM3U")
			if bodyIsPlaylist {
				playlist = true
			} else if contentIsMP4 {
				playlist = false
			}
		}
	}
	if playlist && request.Method == http.MethodHead {
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		writer.WriteHeader(http.StatusOK)
		return
	}
	if playlist && request.Method == http.MethodGet {
		body, err := io.ReadAll(io.LimitReader(reader, 4<<20+1))
		if err != nil || len(body) > 4<<20 {
			stream.nativeLogError(info, "playlist_read_failed", finalURL.String(), err, contentType)
			http.Error(writer, "播放列表过大或读取失败", http.StatusBadGateway)
			return
		}
		text := strings.TrimSpace(strings.TrimPrefix(string(body), "\ufeff"))
		if !strings.HasPrefix(text, "#EXTM3U") {
			stream.nativeLog(info, "playlist_invalid", finalURL.String(), "", 0, contentType)
			http.Error(writer, "播放列表无效", http.StatusBadGateway)
			return
		}
		rewritten, err := stream.nativeRewrite(parts[0], session, text, finalURL.String())
		if err != nil {
			stream.nativeLog(info, "playlist_rewrite", finalURL.String(), "kind="+nativePlaylistKind(text)+" error="+nativeStreamError(err), 0, contentType)
			http.Error(writer, err.Error(), http.StatusBadGateway)
			return
		}
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		_, _ = io.WriteString(writer, session.lanPlaylist(request, rewritten))
		return
	}
	for _, name := range []string{"Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "ETag", "Last-Modified"} {
		if value := response.Header.Get(name); value != "" {
			writer.Header().Set(name, value)
		}
	}
	writer.WriteHeader(response.StatusCode)
	if request.Method == http.MethodGet {
		if buffered := reader.Buffered(); videoResponse && buffered > 0 {
			prefix, _ := reader.Peek(buffered)
			if _, err := writer.Write(prefix); err != nil {
				return
			}
			_, _ = reader.Discard(buffered)
			_ = http.NewResponseController(writer).Flush()
		}
		buf := getStreamCopyBuffer()
		defer putStreamCopyBuffer(buf)
		_, _ = io.CopyBuffer(streamWriterOnly{writer}, streamReaderOnly{reader}, buf[:])
	}
}
