package core

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/html/charset"
)

type castDevice struct {
	ID               string `json:"id"`
	UDN              string `json:"udn,omitempty"`
	Name             string `json:"name"`
	HasVolume        bool   `json:"hasVolume"`
	control          string
	service          string
	renderingControl string
	renderingService string
}

type nativeCast struct {
	mu              sync.Mutex
	devices         map[string]castDevice
	manualDevices   map[string]castDevice
	device          castDevice
	token           string
	currentURI      string
	mode            string
	lanPort         int
	vpnWarning      bool
	trackGeneration uint64
	nextToken       string
	nextURI         string
	nextMode        string
	nextLANPort     int
	nextVPNWarning  bool
	nextVersion     uint64
	nextCancel      context.CancelFunc
	active          bool
	searching       bool
	discoverCancel  context.CancelFunc
	discoverVersion uint64
	playVersion     uint64
	tokenVersion    uint64
	playCancel      context.CancelFunc
	seekVersion     uint64
	resumeCancel    context.CancelFunc
	controls        map[string]*castControlGate
	volumeFailures  int
	volumeSkipUntil time.Time
	muteFailures    int
	muteSkipUntil   time.Time
}

type castControlGate struct {
	ready chan struct{}
	users int
}

type castDescriptionDevice struct {
	Name     string `xml:"friendlyName"`
	UDN      string `xml:"UDN"`
	Services []struct {
		Type    string `xml:"serviceType"`
		Control string `xml:"controlURL"`
	} `xml:"serviceList>service"`
	Devices []castDescriptionDevice `xml:"deviceList>device"`
}

type castDescription struct {
	URLBase string                `xml:"URLBase"`
	Device  castDescriptionDevice `xml:"device"`
}

var castClient = &http.Client{
	Timeout: 6 * time.Second,
	CheckRedirect: func(request *http.Request, via []*http.Request) error {
		if len(via) == 0 || request.URL.Host != via[0].URL.Host || request.URL.Scheme != via[0].URL.Scheme {
			return http.ErrUseLastResponse
		}
		return nil
	},
	Transport: &http.Transport{
		DialContext:           (&net.Dialer{Timeout: 4 * time.Second, KeepAlive: coreDialKeepAlive}).DialContext,
		ResponseHeaderTimeout: 5 * time.Second,
		IdleConnTimeout:       coreIdleConnTimeout,
	},
}

var castSearchTargets = []string{
	"urn:schemas-upnp-org:service:AVTransport:1",
	"urn:schemas-upnp-org:device:MediaRenderer:1",
	"upnp:rootdevice",
	"ssdp:all",
}

func castSearch(target string) []byte {
	return []byte("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: " + target + "\r\n\r\n")
}

func castLocation(packet []byte) string {
	for line := range strings.Lines(string(packet)) {
		name, value, found := strings.Cut(line, ":")
		if found && strings.EqualFold(strings.TrimSpace(name), "location") {
			value = strings.TrimSpace(value)
			if parsed, err := url.Parse(value); err == nil && parsed.Scheme == "http" && parsed.Host != "" {
				return value
			}
		}
	}
	return ""
}

type castNetworkInterface struct {
	name  string
	flags net.Flags
	ips   []net.IP
}

func castNetworkInterfaces() ([]castNetworkInterface, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	items := make([]castNetworkInterface, 0, len(interfaces))
	for _, iface := range interfaces {
		addresses, err := iface.Addrs()
		if err != nil {
			continue
		}
		item := castNetworkInterface{name: iface.Name, flags: iface.Flags}
		for _, address := range addresses {
			if network, ok := address.(*net.IPNet); ok && network.IP.To4() != nil {
				item.ips = append(item.ips, network.IP.To4())
			}
		}
		items = append(items, item)
	}
	sort.SliceStable(items, func(i, j int) bool {
		return castInterfacePriority(items[i].name) < castInterfacePriority(items[j].name)
	})
	return items, nil
}

func castInterfacePriority(name string) int {
	name = strings.ToLower(name)
	for _, prefix := range []string{"en", "eth", "wlan", "wlp", "wi-fi"} {
		if strings.HasPrefix(name, prefix) {
			return 0
		}
	}
	return 1
}

func castVirtualInterface(name string) bool {
	name = strings.ToLower(name)
	for _, prefix := range []string{"utun", "tun", "tap", "ppp", "wg", "tailscale", "ipsec", "docker", "br-", "veth", "virbr", "vmnet", "vbox", "bridge", "zerotier", "zt"} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

func castDiscoveryIPs(interfaces []castNetworkInterface) []net.IP {
	var ips []net.IP
	seen := map[string]bool{}
	for _, iface := range interfaces {
		if iface.flags&net.FlagUp == 0 || iface.flags&net.FlagLoopback != 0 || iface.flags&net.FlagMulticast == 0 || castVirtualInterface(iface.name) {
			continue
		}
		for _, ip := range iface.ips {
			if ip.To4() != nil && ip.IsGlobalUnicast() && !seen[ip.String()] {
				ips = append(ips, ip)
				seen[ip.String()] = true
			}
		}
	}
	return ips
}

func castSearchBindings(interfaces []castNetworkInterface) []net.IP {
	bind := castDiscoveryIPs(interfaces)
	if len(bind) == 0 {
		return []net.IP{nil}
	}
	return bind
}

func castVPNWarning(ip net.IP, interfaces []castNetworkInterface, interfacesErr error) bool {
	v4 := ip.To4()
	if v4 != nil && (v4[0] == 198 && v4[1]&0xfe == 18 || v4[0] == 100 && v4[1]&0xc0 == 64) {
		return true
	}
	if interfacesErr != nil || len(interfaces) == 0 {
		return false
	}
	if len(castDiscoveryIPs(interfaces)) == 0 {
		return true
	}
	for _, iface := range interfaces {
		for _, address := range iface.ips {
			if ip.Equal(address) && castVirtualInterface(iface.name) {
				return true
			}
		}
	}
	return false
}

func castSearchLocationsStream(ctx context.Context) <-chan string {
	locations := make(chan string, 32)
	go func() {
		defer close(locations)
		interfaces, _ := castNetworkInterfaces()
		bind := castSearchBindings(interfaces)
		deadline := time.Now().Add(3 * time.Second)
		if contextDeadline, ok := ctx.Deadline(); ok && contextDeadline.Before(deadline) {
			deadline = contextDeadline
		}
		target := &net.UDPAddr{IP: net.IPv4(239, 255, 255, 250), Port: 1900}
		var group sync.WaitGroup
		for _, ip := range bind {
			conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: ip})
			if err != nil {
				continue
			}
			group.Add(1)
			go func() {
				defer group.Done()
				defer conn.Close()
				sendCtx, cancel := context.WithCancel(ctx)
				_ = conn.SetDeadline(deadline)
				stop := context.AfterFunc(sendCtx, func() { _ = conn.SetDeadline(time.Now()) })
				send := func() {
					for _, search := range castSearchTargets {
						if sendCtx.Err() != nil {
							return
						}
						if _, err := conn.WriteToUDP(castSearch(search), target); err != nil {
							return
						}
					}
				}
				send()
				resent := make(chan struct{})
				go func() {
					defer close(resent)
					timer := time.NewTimer(500 * time.Millisecond)
					defer timer.Stop()
					select {
					case <-sendCtx.Done():
						return
					case <-timer.C:
						send()
					}
				}()
				defer func() {
					cancel()
					<-resent
					stop()
				}()
				buffer := make([]byte, 4096)
				for {
					size, _, err := conn.ReadFromUDP(buffer)
					if err != nil {
						return
					}
					if location := castLocation(buffer[:size]); location != "" {
						select {
						case locations <- location:
						case <-ctx.Done():
							return
						}
					}
				}
			}()
		}
		group.Wait()
	}()
	return locations
}

func castSearchLocations(ctx context.Context) []string {
	found := map[string]bool{}
	for location := range castSearchLocationsStream(ctx) {
		found[location] = true
	}
	locations := make([]string, 0, len(found))
	for location := range found {
		locations = append(locations, location)
	}
	return locations
}

func castService(device castDescriptionDevice, name string) (string, string, bool) {
	prefix := "urn:schemas-upnp-org:service:" + name + ":"
	for _, service := range device.Services {
		serviceType := strings.TrimSpace(service.Type)
		control := strings.TrimSpace(service.Control)
		if strings.HasPrefix(serviceType, prefix) && control != "" && !strings.ContainsAny(serviceType, "\x00\r\n") {
			return serviceType, control, true
		}
	}
	for _, child := range device.Devices {
		if service, control, found := castService(child, name); found {
			return service, control, true
		}
	}
	return "", "", false
}

func castTransportService(device castDescriptionDevice) (string, string, bool) {
	return castService(device, "AVTransport")
}

func castSafeHTTPURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || parsed.Scheme != "http" || parsed.Host == "" || parsed.User != nil || strings.ContainsAny(raw, "\x00\r\n") {
		return nil, errors.New("设备地址无效")
	}
	if ip := net.ParseIP(parsed.Hostname()); ip != nil {
		if !(ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast()) {
			return nil, errors.New("设备地址必须位于局域网")
		}
	} else if parsed.Hostname() != "localhost" && !strings.HasSuffix(strings.ToLower(parsed.Hostname()), ".local") {
		return nil, errors.New("设备地址必须位于局域网")
	}
	return parsed, nil
}

func castDescribe(ctx context.Context, location string) (castDevice, error) {
	parsedLocation, err := castSafeHTTPURL(location)
	if err != nil {
		return castDevice{}, err
	}
	location = parsedLocation.String()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, location, nil)
	if err != nil {
		return castDevice{}, err
	}
	response, err := castClient.Do(request)
	if err != nil {
		return castDevice{}, err
	}
	defer response.Body.Close()
	if response.StatusCode < http.StatusOK || response.StatusCode >= http.StatusMultipleChoices {
		return castDevice{}, fmt.Errorf("设备描述请求失败（HTTP %d）", response.StatusCode)
	}
	var description castDescription
	decoder := xml.NewDecoder(io.LimitReader(response.Body, 1<<20))
	decoder.CharsetReader = charset.NewReaderLabel
	if err := decoder.Decode(&description); err != nil {
		return castDevice{}, err
	}
	service, control, found := castTransportService(description.Device)
	if !found {
		return castDevice{}, errors.New("设备不支持视频投屏")
	}
	renderingService, renderingControl, hasVolume := castService(
		description.Device,
		"RenderingControl",
	)
	base, err := url.Parse(location)
	if err != nil {
		return castDevice{}, err
	}
	if declared, err := url.Parse(strings.TrimSpace(description.URLBase)); err == nil && declared.Host != "" {
		base = declared
	}
	base, err = castSafeHTTPURL(base.String())
	if err != nil || base.Host != parsedLocation.Host {
		return castDevice{}, errors.New("设备描述包含不安全地址")
	}
	reference, err := url.Parse(control)
	if err != nil {
		return castDevice{}, err
	}
	name := strings.TrimSpace(description.Device.Name)
	if name == "" {
		name = base.Hostname()
	}
	controlURL := base.ResolveReference(reference)
	if safeControl, safeErr := castSafeHTTPURL(controlURL.String()); safeErr != nil || safeControl.Host != base.Host {
		return castDevice{}, errors.New("设备控制地址不安全")
	}
	renderingURL := ""
	if hasVolume {
		renderingReference, parseErr := url.Parse(renderingControl)
		if parseErr != nil {
			return castDevice{}, parseErr
		}
		renderingURL = base.ResolveReference(renderingReference).String()
		if safeRendering, safeErr := castSafeHTTPURL(renderingURL); safeErr != nil || safeRendering.Host != base.Host {
			return castDevice{}, errors.New("设备音量控制地址不安全")
		}
	}
	return castDevice{
		ID:               location,
		UDN:              strings.TrimSpace(description.Device.UDN),
		Name:             name,
		HasVolume:        hasVolume,
		control:          controlURL.String(),
		service:          service,
		renderingControl: renderingURL,
		renderingService: renderingService,
	}, nil
}

func (engine *nativeEngine) castDiscover(ctx context.Context) []castDevice {
	engine.cast.mu.Lock()
	version := engine.cast.discoverVersion
	engine.cast.mu.Unlock()
	locations := castSearchLocations(ctx)
	devices := make([]castDevice, len(locations))
	var group sync.WaitGroup
	for index, location := range locations {
		group.Add(1)
		go func() {
			defer group.Done()
			devices[index], _ = castDescribe(ctx, location)
		}()
	}
	group.Wait()
	known := map[string]castDevice{}
	engine.cast.mu.Lock()
	for _, device := range engine.cast.manualDevices {
		castMergeDevice(known, device)
	}
	for _, device := range devices {
		castMergeDevice(known, device)
	}
	if engine.cast.active {
		castMergeDevice(known, engine.cast.device)
	}
	items := castSortedDevices(known)
	if engine.cast.discoverVersion == version {
		engine.cast.devices = known
	}
	engine.cast.mu.Unlock()
	return items
}

func castEscape(value string) string {
	var buffer bytes.Buffer
	_ = xml.EscapeText(&buffer, []byte(value))
	return buffer.String()
}

func castInvokeService(
	ctx context.Context,
	controlURL string,
	serviceType string,
	deviceName string,
	action string,
	arguments ...string,
) (map[string]string, error) {
	var body strings.Builder
	body.WriteString(`<?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>`)
	fmt.Fprintf(&body, `<u:%s xmlns:u="%s"><InstanceID>0</InstanceID>`, action, castEscape(serviceType))
	for index := 0; index+1 < len(arguments); index += 2 {
		fmt.Fprintf(&body, "<%s>%s</%s>", arguments[index], castEscape(arguments[index+1]), arguments[index])
	}
	fmt.Fprintf(&body, `</u:%s></s:Body></s:Envelope>`, action)
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, controlURL, strings.NewReader(body.String()))
	if err != nil {
		return nil, err
	}
	request.Header.Set("Content-Type", `text/xml; charset="utf-8"`)
	request.Header["SOAPACTION"] = []string{`"` + serviceType + "#" + action + `"`}
	response, err := castClient.Do(request)
	if err != nil {
		return nil, fmt.Errorf("连接不上投屏设备「%s」：%w", deviceName, err)
	}
	defer response.Body.Close()
	values, fault, parseErr := castResponseValues(response.Body, action)
	if response.StatusCode != http.StatusOK || fault {
		detail := "HTTP " + strconv.Itoa(response.StatusCode)
		if code := values["errorCode"]; code != "" {
			detail = "错误码 " + code + " " + values["errorDescription"]
		}
		return nil, &castSOAPError{code: values["errorCode"], message: fmt.Sprintf("投屏设备「%s」拒绝了 %s 操作（%s）", deviceName, action, strings.TrimSpace(detail))}
	}
	if parseErr != nil && !errors.Is(parseErr, io.EOF) {
		return nil, fmt.Errorf("投屏设备「%s」响应无效：%w", deviceName, parseErr)
	}
	return values, nil
}

type castSOAPError struct {
	code    string
	message string
}

func (err *castSOAPError) Error() string {
	return err.message
}

type castXMLValue struct {
	XMLName  xml.Name
	Text     string         `xml:",chardata"`
	Children []castXMLValue `xml:",any"`
}

func (value castXMLValue) child(name string) castXMLValue {
	for _, child := range value.Children {
		if strings.EqualFold(child.XMLName.Local, name) {
			return child
		}
	}
	return castXMLValue{}
}

func castResponseValues(body io.Reader, action string) (map[string]string, bool, error) {
	values := map[string]string{}
	var root castXMLValue
	decoder := xml.NewDecoder(io.LimitReader(body, 1<<20))
	decoder.CharsetReader = charset.NewReaderLabel
	if err := decoder.Decode(&root); err != nil {
		return values, false, err
	}
	response := root
	var bodyNode castXMLValue
	if strings.EqualFold(root.XMLName.Local, "Envelope") {
		bodyNode = root.child("Body")
	} else if strings.EqualFold(root.XMLName.Local, "Body") {
		bodyNode = root
	}
	if bodyNode.XMLName.Local != "" {
		if fault := bodyNode.child("Fault"); fault.XMLName.Local != "" {
			response = fault
		} else if matched := bodyNode.child(action + "Response"); matched.XMLName.Local != "" {
			response = matched
		} else if len(bodyNode.Children) > 0 {
			response = bodyNode.Children[0]
		} else {
			response = castXMLValue{}
		}
	}
	fault := strings.EqualFold(response.XMLName.Local, "Fault")
	if fault {
		response = response.child("detail").child("UPnPError")
	}
	for _, child := range response.Children {
		values[child.XMLName.Local] = strings.TrimSpace(child.Text)
	}
	return values, fault, nil
}

func castInvoke(ctx context.Context, device castDevice, action string, arguments ...string) (map[string]string, error) {
	return castInvokeService(ctx, device.control, device.service, device.Name, action, arguments...)
}

func castClock(milliseconds int64) string {
	seconds := max(0, milliseconds) / 1000
	return fmt.Sprintf("%02d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60)
}

var castClockPattern = regexp.MustCompile(`^[0-9]+:[0-5]?[0-9]:[0-5]?[0-9](\.[0-9]+)?$`)

func castParseClock(clock string) (int64, bool) {
	clock = strings.TrimSpace(clock)
	if !castClockPattern.MatchString(clock) {
		return 0, false
	}
	parts := strings.Split(clock, ":")
	hours, hourErr := strconv.ParseInt(parts[0], 10, 64)
	minutes, _ := strconv.ParseInt(parts[1], 10, 64)
	secondsText, fraction, _ := strings.Cut(parts[2], ".")
	seconds, _ := strconv.ParseInt(secondsText, 10, 64)
	milliseconds, _ := strconv.ParseInt((fraction + "000")[:3], 10, 64)
	remainder := minutes*60000 + seconds*1000 + milliseconds
	if hourErr != nil || hours > (math.MaxInt64-remainder)/3600000 {
		return 0, false
	}
	return hours*3600000 + remainder, true
}

func castMilliseconds(clock string) int64 {
	value, _ := castParseClock(clock)
	return value
}

func castState(transport string) string {
	switch transport {
	case "PLAYING":
		return "playing"
	case "PAUSED_PLAYBACK":
		return "paused"
	case "TRANSITIONING":
		return "loading"
	default:
		return "stopped"
	}
}

func (engine *nativeEngine) castStatus(ctx context.Context, device castDevice) (map[string]any, error) {
	engine.cast.mu.Lock()
	token, nextToken, version := engine.cast.token, engine.cast.nextToken, engine.cast.playVersion
	needsLAN := engine.cast.active && engine.cast.mode != "direct" || engine.cast.nextToken != ""
	expectedPort := engine.cast.lanPort
	if expectedPort == 0 {
		expectedPort = engine.cast.nextLANPort
	}
	volumeSkipUntil, muteSkipUntil := engine.cast.volumeSkipUntil, engine.cast.muteSkipUntil
	engine.cast.mu.Unlock()
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	if stream != nil {
		stream.nativeTouch(token)
		stream.nativeTouch(nextToken)
		if needsLAN {
			if err := stream.ensureLAN(ctx); err != nil {
				return nil, err
			}
			currentPort := stream.currentLANPort()
			engine.cast.mu.Lock()
			if !engine.cast.needsLAN() {
				stream.lanClose()
				engine.cast.mu.Unlock()
			} else {
				stale := engine.cast.playVersion != version
				engine.cast.mu.Unlock()
				if !stale && expectedPort > 0 && currentPort != expectedPort {
					return nil, errors.New("局域网投屏端口已变更，请重试")
				}
			}
		}
	}
	var transport, position, volume, mute map[string]string
	var transportErr, positionErr error
	var group sync.WaitGroup
	group.Add(2)
	go func() {
		defer group.Done()
		transport, transportErr = castInvoke(ctx, device, "GetTransportInfo")
	}()
	go func() {
		defer group.Done()
		position, positionErr = castInvoke(ctx, device, "GetPositionInfo")
	}()
	queryVolume := device.HasVolume && time.Now().After(volumeSkipUntil)
	queryMute := device.HasVolume && time.Now().After(muteSkipUntil)
	if queryVolume || queryMute {
		volumeCtx, cancel := context.WithTimeout(ctx, time.Second)
		defer cancel()
		if queryVolume {
			group.Add(1)
			go func() {
				defer group.Done()
				volume, _ = castInvokeService(volumeCtx, device.renderingControl, device.renderingService, device.Name, "GetVolume", "Channel", "Master")
			}()
		}
		if queryMute {
			group.Add(1)
			go func() {
				defer group.Done()
				mute, _ = castInvokeService(volumeCtx, device.renderingControl, device.renderingService, device.Name, "GetMute", "Channel", "Master")
			}()
		}
	}
	group.Wait()
	if transportErr != nil {
		return nil, transportErr
	}
	if positionErr != nil {
		return nil, positionErr
	}
	volumeValue, volumeErr := strconv.Atoi(volume["CurrentVolume"])
	muteValue := strings.ToLower(mute["CurrentMute"])
	volumeKnown := volumeErr == nil
	mutedKnown := muteValue == "0" || muteValue == "1" || muteValue == "false" || muteValue == "true"
	advancedToNext := false
	engine.cast.mu.Lock()
	if engine.cast.playVersion == version {
		if engine.cast.nextURI != "" && engine.cast.nextURI != engine.cast.currentURI && position["TrackURI"] == engine.cast.nextURI {
			token = engine.cast.token
			engine.cast.token, engine.cast.currentURI = engine.cast.nextToken, engine.cast.nextURI
			engine.cast.mode, engine.cast.vpnWarning, engine.cast.lanPort = engine.cast.nextMode, engine.cast.nextVPNWarning, engine.cast.nextLANPort
			engine.cast.tokenVersion = version
			engine.cast.trackGeneration++
			engine.cast.clearNext()
			advancedToNext = true
			engine.cast.seekVersion++
			if engine.cast.resumeCancel != nil {
				engine.cast.resumeCancel()
				engine.cast.resumeCancel = nil
			}
		} else {
			token = ""
		}
		if queryVolume {
			if volumeKnown {
				engine.cast.volumeFailures = 0
				engine.cast.volumeSkipUntil = time.Time{}
			} else {
				engine.cast.volumeFailures++
				if engine.cast.volumeFailures >= 3 {
					engine.cast.volumeSkipUntil = time.Now().Add(15 * time.Second)
				}
			}
		}
		if queryMute {
			if mutedKnown {
				engine.cast.muteFailures = 0
				engine.cast.muteSkipUntil = time.Time{}
			} else {
				engine.cast.muteFailures++
				if engine.cast.muteFailures >= 3 {
					engine.cast.muteSkipUntil = time.Now().Add(15 * time.Second)
				}
			}
		}
	}
	mode := engine.cast.mode
	if mode != "direct" {
		mode = "relay"
	}
	warning := engine.cast.vpnWarning
	trackGeneration := engine.cast.trackGeneration
	if engine.cast.playVersion != version {
		token = ""
	}
	engine.cast.mu.Unlock()
	engine.castReleaseToken(token)
	relTime, relTimeValid := castParseClock(position["RelTime"])
	return map[string]any{
		"transportState":  transport["CurrentTransportState"],
		"advancedToNext":  advancedToNext,
		"trackGeneration": trackGeneration,
		"mode":            mode,
		"vpnWarning":      warning,
		"relTimeValid":    relTimeValid,
		"state":           castState(transport["CurrentTransportState"]),
		"positionMs":      relTime,
		"durationMs":      castMilliseconds(position["TrackDuration"]),
		"canVolume":       device.HasVolume,
		"volume":          max(0, min(volumeValue, 100)),
		"volumeKnown":     volumeKnown,
		"muted":           muteValue == "1" || muteValue == "true",
		"mutedKnown":      mutedKnown,
	}, nil
}

func castMetadata(title, address, contentType string, durationMS int64, coverURL string) string {
	mime, class := castMediaType(address, contentType)
	duration, cover := "", ""
	if durationMS > 0 {
		duration = ` duration="` + castEscape(castClock(durationMS)) + `"`
	}
	if IsProviderHTTPMediaURL(coverURL) {
		cover = `<upnp:albumArtURI>` + castEscape(coverURL) + `</upnp:albumArtURI>`
	}
	return `<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1"><dc:title>` +
		castEscape(title) + `</dc:title><upnp:class>` + castEscape(class) + `</upnp:class>` + cover + `<res protocolInfo="` + castEscape("http-get:*:"+mime+":*") + `"` + duration + `>` +
		castEscape(address) + `</res></item></DIDL-Lite>`
}

func castMediaType(address, contentType string) (string, string) {
	parsed, _ := url.Parse(address)
	extension := ""
	if parsed != nil {
		extension = strings.ToLower(filepath.Ext(parsed.Path))
	}
	switch extension {
	case ".m3u8":
		return "application/vnd.apple.mpegurl", "object.item.videoItem"
	case ".m4a":
		return "audio/mp4", "object.item.audioItem.musicTrack"
	case ".mp3":
		return "audio/mpeg", "object.item.audioItem.musicTrack"
	case ".aac":
		return "audio/aac", "object.item.audioItem.musicTrack"
	case ".flac":
		return "audio/flac", "object.item.audioItem.musicTrack"
	case ".ogg":
		return "audio/ogg", "object.item.audioItem.musicTrack"
	}
	mediaType := strings.ToLower(strings.TrimSpace(strings.SplitN(contentType, ";", 2)[0]))
	if mediaType == "application/vnd.apple.mpegurl" || mediaType == "application/x-mpegurl" {
		return "application/vnd.apple.mpegurl", "object.item.videoItem"
	}
	if strings.HasPrefix(mediaType, "audio/") {
		return mediaType, "object.item.audioItem.musicTrack"
	}
	return "video/mp4", "object.item.videoItem"
}

type castMediaSource struct {
	localFile string
	media     *ProviderMedia
	source    string
}

type castMediaAddress struct {
	address     string
	token       string
	mode        string
	lanPort     int
	vpnWarning  bool
	contentType string
	stream      *nativeStreamServer
}

func castValidatePlayInput(input nativeInput) error {
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return errors.New("剧集信息无效")
	}
	switch input.RelayMode {
	case "", "auto", "relay", "direct":
		return nil
	default:
		return errors.New("投屏传输模式无效")
	}
}

func (engine *nativeEngine) castResolveMedia(ctx context.Context, input nativeInput) (castMediaSource, error) {
	resolved := castMediaSource{source: SourceFromDramaID(input.Drama.ID)}
	if engine.downloads != nil && input.RelayMode != "direct" {
		if plan, found, err := engine.downloads.localChapterPlan(input.Drama.ID, input.Index, input.Chapter.ID); err == nil && found {
			switch strings.ToLower(filepath.Ext(plan.URL)) {
			case ".mp4", ".m4a", ".mp3", ".aac", ".flac", ".ogg":
				if info, err := os.Stat(plan.URL); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
					resolved.localFile = plan.URL
					return resolved, nil
				}
			}
		}
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	media, err := engine.downloader.resolveProviderMedia(ctx, task)
	if err != nil {
		return resolved, err
	}
	choices := nativePlaybackChoices(media, input.Quality).media
	if input.RouteIndex >= 0 && input.RouteIndex < len(choices) && IsProviderHTTPMediaURL(choices[input.RouteIndex].URL) {
		resolved.media = &choices[input.RouteIndex]
	} else {
		for index := range choices {
			if IsProviderHTTPMediaURL(choices[index].URL) {
				resolved.media = &choices[index]
				break
			}
		}
	}
	if resolved.media == nil {
		return resolved, errors.New("站源未返回有效的播放地址")
	}
	return resolved, nil
}

func (engine *nativeEngine) castDirectAllowed(ctx context.Context, source castMediaSource, relayMode string) bool {
	media := source.media
	if relayMode == "relay" || source.localFile != "" || media == nil || !IsProviderHTTPMediaURL(media.URL) {
		return false
	}
	if relayMode == "direct" {
		return true
	}
	if len(media.CENCKey) != 0 || len(media.HLSKey) != 0 || strings.TrimSpace(media.Referer) != "" || media.Credentials != nil || media.Playlist != "" {
		return false
	}
	parsed, err := url.Parse(media.URL)
	if err != nil || strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8") && engine.downloader.filterHLSAdsEnabled() {
		return false
	}
	if engine.downloader != nil && engine.downloader.proxyRouter != nil {
		request, err := http.NewRequestWithContext(withProxySource(ctx, source.source), http.MethodGet, media.URL, nil)
		if err != nil {
			return false
		}
		proxy, err := engine.downloader.proxyRouter.proxy(request)
		if err != nil || proxy != nil {
			return false
		}
	}
	return true
}

func (engine *nativeEngine) castOpenMedia(ctx context.Context, source castMediaSource, direct bool) (castMediaAddress, error) {
	media := castMediaAddress{mode: "direct"}
	if direct {
		media.address = source.media.URL
		media.contentType, _ = castMediaType(media.address, "")
		return media, nil
	}
	stream, err := engine.streamServer()
	if err != nil {
		return media, err
	}
	media.mode, media.stream = "relay", stream
	if source.localFile != "" {
		media.address, media.token = stream.nativeOpenLocalFile(source.source, source.localFile)
	} else {
		media.address, media.token = stream.nativeOpen(source.source, *source.media, true)
		if len(source.media.CENCKey) > 0 {
			if err := stream.nativeDecrypt(ctx, media.token, *source.media); err != nil {
				engine.castReleaseToken(media.token)
				return castMediaAddress{}, err
			}
		}
	}
	media.contentType, _ = castMediaType(media.address, "")
	return media, nil
}

func (media *castMediaAddress) prepareLAN(ctx context.Context, device castDevice) error {
	if media.mode != "relay" {
		return ctx.Err()
	}
	control, err := url.Parse(device.control)
	if err != nil {
		return err
	}
	origin, warning, err := media.stream.lanOriginContext(ctx, control.Host)
	if err != nil {
		return err
	}
	local, err := url.Parse(media.address)
	if err != nil {
		return err
	}
	media.address, media.vpnWarning, media.lanPort = origin+local.EscapedPath(), warning, media.stream.currentLANPort()
	return nil
}

func (media castMediaAddress) metadata(input nativeInput, source castMediaSource) string {
	duration := input.DurationMS
	if duration <= 0 && source.media != nil {
		duration = source.media.Duration.Milliseconds()
	}
	cover := input.Cover
	if cover == "" {
		cover = input.Drama.Cover
	}
	title := strings.TrimSpace(input.Drama.Title + " 第 " + strconv.Itoa(input.Index) + " 集")
	return castMetadata(title, media.address, media.contentType, duration, cover)
}

func (engine *nativeEngine) castPlay(ctx context.Context, input nativeInput) (any, error) {
	if err := castValidatePlayInput(input); err != nil {
		return nil, err
	}
	playCtx, cancel := context.WithCancel(ctx)
	engine.cast.mu.Lock()
	device, known := engine.cast.devices[input.Device]
	if !known {
		device, known = engine.cast.manualDevices[input.Device]
	}
	if !known && engine.cast.active && engine.cast.device.ID == input.Device {
		device, known = engine.cast.device, true
	}
	if !known {
		engine.cast.mu.Unlock()
		cancel()
		return nil, errors.New("投屏设备已失效，请重新搜索")
	}
	previous, previousToken, wasActive := engine.cast.device, engine.cast.token, engine.cast.active
	previousNext := engine.cast.clearNext()
	engine.cast.playVersion++
	engine.cast.seekVersion++
	if engine.cast.playCancel != nil {
		engine.cast.playCancel()
	}
	engine.cast.playCancel = cancel
	if engine.cast.resumeCancel != nil {
		engine.cast.resumeCancel()
		engine.cast.resumeCancel = nil
	}
	engine.cast.volumeFailures, engine.cast.muteFailures = 0, 0
	engine.cast.volumeSkipUntil, engine.cast.muteSkipUntil = time.Time{}, time.Time{}
	version, seekVersion := engine.cast.playVersion, engine.cast.seekVersion
	engine.cast.mu.Unlock()
	engine.castReleaseToken(previousNext)
	defer func() {
		cancel()
		engine.cast.mu.Lock()
		if engine.cast.playVersion == version {
			engine.cast.playCancel = nil
		}
		engine.cast.mu.Unlock()
	}()
	ctx = playCtx
	completed, installed := false, false
	var media castMediaAddress
	defer func() {
		if !completed {
			if installed || wasActive {
				engine.castReleaseVersion(version)
			}
			engine.castReleaseToken(media.token)
		}
	}()
	source, err := engine.castResolveMedia(ctx, input)
	if err != nil {
		return nil, err
	}
	media, err = engine.castOpenMedia(ctx, source, engine.castDirectAllowed(ctx, source, input.RelayMode))
	if err != nil {
		return nil, err
	}
	engine.cast.mu.Lock()
	if engine.cast.playVersion != version || ctx.Err() != nil {
		engine.cast.mu.Unlock()
		return nil, errors.New("投屏请求已过期，请重试")
	}
	engine.cast.device, engine.cast.token, engine.cast.active = device, media.token, true
	engine.cast.currentURI, engine.cast.mode, engine.cast.lanPort, engine.cast.vpnWarning = "", media.mode, 0, false
	engine.cast.tokenVersion, engine.cast.trackGeneration = version, 1
	installed = true
	engine.cast.mu.Unlock()
	if wasActive {
		stopCtx, stop := context.WithTimeout(ctx, 2*time.Second)
		_, _ = engine.castInvokeCurrent(stopCtx, previous, version, "Stop")
		stop()
	}
	engine.castReleaseToken(previousToken)
	for attempt := 0; attempt < 2; attempt++ {
		if ctx.Err() != nil || !engine.castCurrent(version) {
			return nil, errors.New("投屏请求已过期，请重试")
		}
		if err := media.prepareLAN(ctx, device); err != nil {
			return nil, err
		}
		_, err = engine.castInvokeCurrent(ctx, device, version, "SetAVTransportURI", "CurrentURI", media.address, "CurrentURIMetaData", media.metadata(input, source))
		if err == nil {
			_, err = engine.castInvokeCurrent(ctx, device, version, "Play", "Speed", "1")
		}
		if err == nil {
			break
		}
		var refusal *castSOAPError
		if media.mode != "direct" || input.RelayMode == "direct" || ctx.Err() != nil || !engine.castCurrent(version) || !errors.As(err, &refusal) {
			return nil, err
		}
		media, err = engine.castOpenMedia(ctx, source, false)
		if err != nil {
			return nil, err
		}
		engine.cast.mu.Lock()
		if engine.cast.playVersion != version || !engine.cast.active || ctx.Err() != nil {
			engine.cast.mu.Unlock()
			return nil, errors.New("投屏请求已过期，请重试")
		}
		engine.cast.token, engine.cast.mode = media.token, media.mode
		engine.cast.mu.Unlock()
	}
	engine.cast.mu.Lock()
	if engine.cast.playVersion != version || !engine.cast.active || ctx.Err() != nil {
		engine.cast.mu.Unlock()
		return nil, errors.New("投屏请求已过期，请重试")
	}
	engine.cast.currentURI, engine.cast.lanPort, engine.cast.vpnWarning = media.address, media.lanPort, media.vpnWarning
	if input.StartMS > 0 && engine.cast.seekVersion == seekVersion {
		resumeCtx, stopResume := context.WithTimeout(context.WithoutCancel(ctx), 15*time.Second)
		engine.cast.resumeCancel = stopResume
		go func() {
			defer stopResume()
			engine.castResume(resumeCtx, device, input.StartMS, version, seekVersion)
			engine.cast.mu.Lock()
			if engine.cast.playVersion == version && engine.cast.seekVersion == seekVersion {
				engine.cast.resumeCancel = nil
			}
			engine.cast.mu.Unlock()
		}()
	}
	engine.cast.mu.Unlock()
	engine.castReleaseToken("")
	completed = true
	return map[string]any{"name": device.Name, "mode": media.mode, "vpnWarning": media.vpnWarning}, nil
}

func (engine *nativeEngine) castSetNext(ctx context.Context, input nativeInput) (any, error) {
	if err := castValidatePlayInput(input); err != nil {
		return nil, err
	}
	nextCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	engine.cast.mu.Lock()
	if !engine.cast.active || input.Device != "" && input.Device != engine.cast.device.ID {
		engine.cast.mu.Unlock()
		return nil, errors.New("当前没有正在进行的投屏")
	}
	device, version, currentURI := engine.cast.device, engine.cast.playVersion, engine.cast.currentURI
	auto := input.RelayMode == "" || input.RelayMode == "auto"
	preferRelay := auto && engine.cast.mode != "direct"
	engine.cast.nextVersion++
	nextVersion := engine.cast.nextVersion
	if engine.cast.nextCancel != nil {
		engine.cast.nextCancel()
	}
	engine.cast.nextCancel = cancel
	engine.cast.mu.Unlock()
	var media castMediaAddress
	completed := false
	defer func() {
		engine.cast.mu.Lock()
		if engine.cast.nextVersion == nextVersion {
			engine.cast.nextCancel = nil
		}
		engine.cast.mu.Unlock()
		if !completed {
			engine.castReleaseToken(media.token)
		} else {
			engine.castReleaseToken("")
		}
	}()
	source, err := engine.castResolveMedia(nextCtx, input)
	if err != nil {
		return nil, err
	}
	media, err = engine.castOpenMedia(nextCtx, source, !preferRelay && engine.castDirectAllowed(nextCtx, source, input.RelayMode))
	if err != nil {
		return nil, err
	}
	unlock, err := engine.castLockControl(nextCtx, device)
	if err != nil {
		return nil, err
	}
	defer unlock()
	for attempt := 0; attempt < 2; attempt++ {
		if nextCtx.Err() != nil || !engine.castNextCurrent(version, nextVersion) {
			return nil, errors.New("投屏请求已过期，请重试")
		}
		if err := media.prepareLAN(nextCtx, device); err != nil {
			return nil, err
		}
		if !engine.castNextCurrent(version, nextVersion) {
			return nil, errors.New("投屏请求已过期，请重试")
		}
		if currentURI != "" && media.address == currentURI {
			return map[string]any{"supported": false}, nil
		}
		_, err = castInvoke(nextCtx, device, "SetNextAVTransportURI", "NextURI", media.address, "NextURIMetaData", media.metadata(input, source))
		if err == nil {
			break
		}
		if nextCtx.Err() != nil || !engine.castNextCurrent(version, nextVersion) {
			return nil, err
		}
		var refusal *castSOAPError
		if !errors.As(err, &refusal) {
			return nil, err
		}
		if !auto || media.mode != "direct" || refusal.code == "401" || refusal.code == "501" {
			return map[string]any{"supported": false}, nil
		}
		media, err = engine.castOpenMedia(nextCtx, source, false)
		if err != nil {
			return nil, err
		}
	}
	engine.cast.mu.Lock()
	if engine.cast.playVersion != version || engine.cast.nextVersion != nextVersion || !engine.cast.active || nextCtx.Err() != nil {
		engine.cast.mu.Unlock()
		return nil, errors.New("投屏请求已过期，请重试")
	}
	previousToken := engine.cast.nextToken
	engine.cast.nextToken, engine.cast.nextURI = media.token, media.address
	engine.cast.nextMode, engine.cast.nextLANPort, engine.cast.nextVPNWarning = media.mode, media.lanPort, media.vpnWarning
	engine.cast.mu.Unlock()
	completed = true
	engine.castReleaseToken(previousToken)
	return map[string]any{"supported": true, "mode": media.mode}, nil
}

func (engine *nativeEngine) castNextCurrent(version, nextVersion uint64) bool {
	engine.cast.mu.Lock()
	defer engine.cast.mu.Unlock()
	return engine.cast.active && engine.cast.playVersion == version && engine.cast.nextVersion == nextVersion
}

func (engine *nativeEngine) castCurrent(version uint64) bool {
	engine.cast.mu.Lock()
	defer engine.cast.mu.Unlock()
	return engine.cast.playVersion == version && engine.cast.active
}

func (engine *nativeEngine) castLockControl(ctx context.Context, device castDevice) (func(), error) {
	engine.cast.mu.Lock()
	if engine.cast.controls == nil {
		engine.cast.controls = map[string]*castControlGate{}
	}
	gate := engine.cast.controls[device.control]
	if gate == nil {
		gate = &castControlGate{ready: make(chan struct{}, 1)}
		engine.cast.controls[device.control] = gate
	}
	gate.users++
	engine.cast.mu.Unlock()
	releaseUser := func() {
		engine.cast.mu.Lock()
		gate.users--
		if gate.users == 0 {
			delete(engine.cast.controls, device.control)
		}
		engine.cast.mu.Unlock()
	}
	select {
	case gate.ready <- struct{}{}:
		return func() {
			<-gate.ready
			releaseUser()
		}, nil
	case <-ctx.Done():
		releaseUser()
		return nil, ctx.Err()
	}
}

func (engine *nativeEngine) castInvokeCurrent(ctx context.Context, device castDevice, version uint64, action string, arguments ...string) (map[string]string, error) {
	unlock, err := engine.castLockControl(ctx, device)
	if err != nil {
		return nil, err
	}
	defer unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if !engine.castCurrent(version) {
		return nil, errors.New("投屏请求已过期，请重试")
	}
	return castInvoke(ctx, device, action, arguments...)
}

func (engine *nativeEngine) castSeek(ctx context.Context, device castDevice, startMS int64, version, seekVersion uint64) error {
	unlock, err := engine.castLockControl(ctx, device)
	if err != nil {
		return err
	}
	defer unlock()
	engine.cast.mu.Lock()
	current := engine.cast.playVersion == version && engine.cast.seekVersion == seekVersion && engine.cast.active
	engine.cast.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if !current {
		return errors.New("投屏请求已过期，请重试")
	}
	_, err = castInvoke(ctx, device, "Seek", "Unit", "REL_TIME", "Target", castClock(startMS))
	return err
}

func castWait(ctx context.Context, duration time.Duration) bool {
	timer := time.NewTimer(duration)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return ctx.Err() == nil
	}
}

func (engine *nativeEngine) castResumeCurrent(version, seekVersion uint64) bool {
	engine.cast.mu.Lock()
	defer engine.cast.mu.Unlock()
	return engine.cast.playVersion == version && engine.cast.seekVersion == seekVersion && engine.cast.active
}

func (engine *nativeEngine) castResume(ctx context.Context, device castDevice, startMS int64, version, seekVersion uint64) {
	for ctx.Err() == nil && engine.castResumeCurrent(version, seekVersion) {
		transport, err := castInvoke(ctx, device, "GetTransportInfo")
		if err != nil {
			return
		}
		if transport["CurrentTransportState"] != "PLAYING" {
			if !castWait(ctx, 500*time.Millisecond) {
				return
			}
			continue
		}
		if !castWait(ctx, 350*time.Millisecond) || engine.castSeek(ctx, device, startMS, version, seekVersion) != nil {
			return
		}
		if !castWait(ctx, 600*time.Millisecond) || !engine.castResumeCurrent(version, seekVersion) {
			return
		}
		position, err := castInvoke(ctx, device, "GetPositionInfo")
		if err != nil {
			return
		}
		relTime, valid := castParseClock(position["RelTime"])
		delta := relTime - max(0, startMS)
		if valid && (delta < -5000 || delta > 5000) {
			_ = engine.castSeek(ctx, device, startMS, version, seekVersion)
		}
		return
	}
}

func (cast *nativeCast) clearNext() string {
	token := cast.nextToken
	cast.nextVersion++
	if cast.nextCancel != nil {
		cast.nextCancel()
		cast.nextCancel = nil
	}
	cast.nextToken, cast.nextURI, cast.nextMode, cast.nextLANPort, cast.nextVPNWarning = "", "", "", 0, false
	return token
}

func (cast *nativeCast) needsLAN() bool {
	return cast.active && cast.mode != "direct" || cast.nextToken != "" || cast.nextCancel != nil
}

func (engine *nativeEngine) castClear(stream *nativeStreamServer) {
	token, nextToken := engine.cast.token, engine.cast.clearNext()
	if engine.cast.playCancel != nil {
		engine.cast.playCancel()
		engine.cast.playCancel = nil
	}
	if engine.cast.resumeCancel != nil {
		engine.cast.resumeCancel()
		engine.cast.resumeCancel = nil
	}
	engine.cast.seekVersion++
	engine.cast.token, engine.cast.currentURI, engine.cast.active, engine.cast.tokenVersion = "", "", false, 0
	engine.cast.mode, engine.cast.lanPort, engine.cast.vpnWarning, engine.cast.trackGeneration = "", 0, false, 0
	if stream != nil {
		stream.nativeRelease(token)
		stream.nativeRelease(nextToken)
		stream.lanClose()
	}
}

func (engine *nativeEngine) castRelease() {
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	engine.cast.mu.Lock()
	engine.cast.playVersion++
	engine.castClear(stream)
	engine.cast.mu.Unlock()
}

func (engine *nativeEngine) castReleaseVersion(version uint64) {
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	engine.cast.mu.Lock()
	if engine.cast.playVersion == version {
		engine.castClear(stream)
	}
	engine.cast.mu.Unlock()
}

func (engine *nativeEngine) castReleaseToken(token string) {
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	engine.cast.mu.Lock()
	if token != "" && engine.cast.token == token {
		if engine.cast.tokenVersion == engine.cast.playVersion {
			if engine.cast.playCancel != nil {
				engine.cast.playCancel()
				engine.cast.playCancel = nil
			}
			engine.cast.seekVersion++
		}
		if engine.cast.resumeCancel != nil {
			engine.cast.resumeCancel()
			engine.cast.resumeCancel = nil
		}
		nextToken := engine.cast.clearNext()
		engine.cast.token, engine.cast.currentURI, engine.cast.active, engine.cast.tokenVersion = "", "", false, 0
		engine.cast.mode, engine.cast.lanPort, engine.cast.vpnWarning, engine.cast.trackGeneration = "", 0, false, 0
		if stream != nil {
			stream.nativeRelease(nextToken)
		}
	} else if token != "" && engine.cast.nextToken == token {
		engine.cast.clearNext()
	}
	if stream != nil {
		stream.nativeRelease(token)
		if !engine.cast.needsLAN() {
			stream.lanClose()
		}
	}
	engine.cast.mu.Unlock()
}

func castDeviceKey(device castDevice) string {
	if udn := strings.TrimSpace(device.UDN); udn != "" {
		return "udn:" + strings.ToLower(udn)
	}
	return "id:" + device.ID
}

func castMergeDevice(devices map[string]castDevice, device castDevice) {
	if device.ID == "" {
		return
	}
	key := castDeviceKey(device)
	for id, known := range devices {
		if id != device.ID && castDeviceKey(known) == key {
			delete(devices, id)
		}
	}
	devices[device.ID] = device
}

func castSortedDevices(devices map[string]castDevice) []castDevice {
	items := make([]castDevice, 0, len(devices))
	for _, device := range devices {
		items = append(items, device)
	}
	sort.Slice(items, func(i, j int) bool {
		if items[i].Name == items[j].Name {
			return items[i].ID < items[j].ID
		}
		return items[i].Name < items[j].Name
	})
	seen := map[string]bool{}
	unique := make([]castDevice, 0, len(items))
	for _, device := range items {
		if key := castDeviceKey(device); !seen[key] {
			seen[key] = true
			unique = append(unique, device)
		}
	}
	return unique
}

func (engine *nativeEngine) castRemember(device castDevice) {
	engine.castRememberDevice(device, true)
}

func (engine *nativeEngine) castRememberDevice(device castDevice, rememberManual bool) {
	engine.cast.mu.Lock()
	if engine.cast.devices == nil {
		engine.cast.devices = map[string]castDevice{}
	}
	if rememberManual {
		if engine.cast.manualDevices == nil {
			engine.cast.manualDevices = map[string]castDevice{}
		}
		engine.cast.manualDevices[device.ID] = device
	}
	castMergeDevice(engine.cast.devices, device)
	engine.cast.mu.Unlock()
}

func (engine *nativeEngine) castRememberIfCurrent(version uint64, device castDevice) {
	engine.cast.mu.Lock()
	if engine.cast.discoverVersion == version {
		if engine.cast.devices == nil {
			engine.cast.devices = map[string]castDevice{}
		}
		castMergeDevice(engine.cast.devices, device)
	}
	engine.cast.mu.Unlock()
}

func castManualCandidates(address string) ([]string, error) {
	trimmed := strings.TrimSpace(address)
	if trimmed == "" || strings.ContainsAny(trimmed, "\x00\r\n") {
		return nil, errors.New("请输入电视 IP 或设备描述地址")
	}
	if strings.Contains(trimmed, "://") {
		parsed, err := castSafeHTTPURL(trimmed)
		if err != nil {
			return nil, err
		}
		return []string{parsed.String()}, nil
	}
	host := trimmed
	port := 0
	if parsedHost, parsedPort, err := net.SplitHostPort(trimmed); err == nil {
		host = parsedHost
		port, err = strconv.Atoi(parsedPort)
		if err != nil || port < 1 || port > 65535 {
			return nil, errors.New("设备端口无效")
		}
	} else if strings.Count(trimmed, ":") == 1 {
		parts := strings.SplitN(trimmed, ":", 2)
		host = parts[0]
		var parseErr error
		port, parseErr = strconv.Atoi(parts[1])
		if parseErr != nil || port < 1 || port > 65535 {
			return nil, errors.New("设备端口无效")
		}
	}
	host = strings.Trim(host, "[]")
	if net.ParseIP(host) == nil {
		return nil, errors.New("请输入有效的局域网 IP")
	}
	if _, err := castSafeHTTPURL("http://" + net.JoinHostPort(host, "80")); err != nil {
		return nil, err
	}
	paths := []struct {
		port int
		path string
	}{
		{80, "/description.xml"},
		{80, "/desc.xml"},
		{80, "/rootDesc.xml"},
		{80, "/dlna/Render/desc.xml"},
		{49152, "/description.xml"},
		{49152, "/desc.xml"},
		{49152, "/rootDesc.xml"},
		{49152, "/dlna/Render/desc.xml"},
		{49153, "/description.xml"},
		{55000, "/dmr/ddd.xml"},
		{1400, "/xml/device_description.xml"},
		{8200, "/rootDesc.xml"},
	}
	for _, port := range []int{49154, 38400, 52235, 25826, 8080, 9999, 1540} {
		for _, path := range []string{"/description.xml", "/desc.xml", "/rootDesc.xml", "/dlna/Render/desc.xml"} {
			paths = append(paths, struct {
				port int
				path string
			}{port, path})
		}
	}
	candidates := make([]string, 0, len(paths))
	seen := map[string]bool{}
	for _, candidate := range paths {
		if port != 0 && candidate.port != port {
			continue
		}
		location := "http://" + net.JoinHostPort(host, strconv.Itoa(candidate.port)) + candidate.path
		if !seen[location] {
			seen[location] = true
			candidates = append(candidates, location)
		}
	}
	if port != 0 {
		for _, path := range []string{
			"/description.xml",
			"/desc.xml",
			"/rootDesc.xml",
			"/dlna/Render/desc.xml",
			"/dmr/ddd.xml",
			"/xml/device_description.xml",
		} {
			location := "http://" + net.JoinHostPort(host, strconv.Itoa(port)) + path
			if !seen[location] {
				seen[location] = true
				candidates = append(candidates, location)
			}
		}
	}
	return candidates, nil
}

func (engine *nativeEngine) castAddDevice(ctx context.Context, address string, rememberManual bool) (castDevice, error) {
	candidates, err := castManualCandidates(address)
	if err != nil {
		return castDevice{}, err
	}
	probeCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	found := make(chan castDevice, 1)
	var once sync.Once
	var group sync.WaitGroup
	for _, candidate := range candidates {
		group.Add(1)
		go func(location string) {
			defer group.Done()
			device, describeErr := castDescribe(probeCtx, location)
			if describeErr == nil {
				once.Do(func() {
					found <- device
					cancel()
				})
			}
		}(candidate)
	}
	group.Wait()
	select {
	case device := <-found:
		if ctx.Err() != nil {
			return castDevice{}, ctx.Err()
		}
		engine.castRememberDevice(device, rememberManual)
		return device, nil
	default:
		return castDevice{}, errors.New("未找到支持 DLNA 投屏的设备，请检查 IP 和局域网连接")
	}
}

func (engine *nativeEngine) castDiscoverStart(ctx context.Context) {
	engine.cast.mu.Lock()
	if engine.cast.discoverCancel != nil {
		engine.cast.discoverCancel()
	}
	discoverCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
	searchCtx, stopSearch := context.WithTimeout(discoverCtx, 3*time.Second)
	engine.cast.discoverCancel = cancel
	engine.cast.discoverVersion++
	version := engine.cast.discoverVersion
	engine.cast.searching = true
	engine.cast.devices = map[string]castDevice{}
	for _, device := range engine.cast.manualDevices {
		castMergeDevice(engine.cast.devices, device)
	}
	if engine.cast.active {
		castMergeDevice(engine.cast.devices, engine.cast.device)
	}
	engine.cast.mu.Unlock()
	go func() {
		defer stopSearch()
		seen := map[string]bool{}
		var group sync.WaitGroup
		sem := make(chan struct{}, 4)
		for location := range castSearchLocationsStream(searchCtx) {
			if seen[location] {
				continue
			}
			seen[location] = true
			select {
			case sem <- struct{}{}:
			case <-discoverCtx.Done():
				break
			}
			if discoverCtx.Err() != nil {
				break
			}
			group.Add(1)
			go func(location string) {
				defer group.Done()
				defer func() { <-sem }()
				describeCtx, stopDescribe := context.WithTimeout(discoverCtx, 2500*time.Millisecond)
				defer stopDescribe()
				if device, err := castDescribe(describeCtx, location); err == nil {
					engine.castRememberIfCurrent(version, device)
				}
			}(location)
		}
		group.Wait()
		cancel()
		engine.cast.mu.Lock()
		if engine.cast.discoverVersion == version {
			engine.cast.searching = false
			engine.cast.discoverCancel = nil
		}
		engine.cast.mu.Unlock()
	}()
}

func (engine *nativeEngine) castDiscoverStop() {
	engine.cast.mu.Lock()
	defer engine.cast.mu.Unlock()
	if engine.cast.discoverCancel != nil {
		engine.cast.discoverCancel()
		engine.cast.discoverCancel = nil
	}
	engine.cast.discoverVersion++
	engine.cast.searching = false
}

func (engine *nativeEngine) castDiscoverPoll() map[string]any {
	engine.cast.mu.Lock()
	items := castSortedDevices(engine.cast.devices)
	searching := engine.cast.searching
	engine.cast.mu.Unlock()
	return map[string]any{"items": items, "searching": searching}
}

func (engine *nativeEngine) nativeCast(ctx context.Context, input nativeInput) (any, error) {
	if input.Command == "discover" {
		return map[string]any{"items": engine.castDiscover(ctx)}, nil
	}
	if input.Command == "discoverStart" {
		engine.castDiscoverStart(ctx)
		return engine.castDiscoverPoll(), nil
	}
	if input.Command == "discoverStop" {
		engine.castDiscoverStop()
		return true, nil
	}
	if input.Command == "discoverPoll" {
		return engine.castDiscoverPoll(), nil
	}
	if input.Command == "addDevice" || input.Command == "probeDevice" {
		address := input.URL
		if strings.TrimSpace(address) == "" {
			address = input.Address
		}
		if strings.TrimSpace(address) == "" {
			address = input.Device
		}
		return engine.castAddDevice(ctx, address, input.Command == "addDevice")
	}
	if input.Command == "play" {
		return engine.castPlay(ctx, input)
	}
	if input.Command == "setNext" {
		return engine.castSetNext(ctx, input)
	}
	engine.cast.mu.Lock()
	device, active, token := engine.cast.device, engine.cast.active, engine.cast.token
	if input.Command == "stop" {
		engine.cast.playVersion++
		engine.cast.nextVersion++
		if engine.cast.nextCancel != nil {
			engine.cast.nextCancel()
			engine.cast.nextCancel = nil
		}
		if engine.cast.playCancel != nil {
			engine.cast.playCancel()
			engine.cast.playCancel = nil
		}
	}
	if input.Command == "stop" || input.Command == "seek" {
		engine.cast.seekVersion++
		if engine.cast.resumeCancel != nil {
			engine.cast.resumeCancel()
			engine.cast.resumeCancel = nil
		}
	}
	version, seekVersion := engine.cast.playVersion, engine.cast.seekVersion
	engine.cast.mu.Unlock()
	if input.Command == "stop" {
		var err error
		if active {
			stopCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
			var unlock func()
			unlock, err = engine.castLockControl(stopCtx, device)
			if err == nil {
				engine.cast.mu.Lock()
				shouldStop := engine.cast.playVersion == version || !engine.cast.active || engine.cast.device.control != device.control
				engine.cast.mu.Unlock()
				if shouldStop {
					if err = stopCtx.Err(); err == nil {
						_, err = castInvoke(stopCtx, device, "Stop")
					}
				}
				unlock()
			}
			cancel()
		}
		engine.castReleaseVersion(version)
		engine.castReleaseToken(token)
		return true, err
	}
	if !active {
		return nil, errors.New("当前没有正在进行的投屏")
	}
	switch input.Command {
	case "status":
		return engine.castStatus(ctx, device)
	case "volume":
		if !device.HasVolume {
			return nil, errors.New("当前投屏设备不支持音量控制")
		}
		if input.Volume < 0 || input.Volume > 100 {
			return nil, errors.New("投屏音量必须在 0 到 100 之间")
		}
		_, err := castInvokeService(
			ctx,
			device.renderingControl,
			device.renderingService,
			device.Name,
			"SetVolume",
			"Channel",
			"Master",
			"DesiredVolume",
			strconv.Itoa(input.Volume),
		)
		return true, err
	case "mute":
		if !device.HasVolume {
			return nil, errors.New("当前投屏设备不支持静音控制")
		}
		muted := "0"
		if input.Muted {
			muted = "1"
		}
		_, err := castInvokeService(
			ctx,
			device.renderingControl,
			device.renderingService,
			device.Name,
			"SetMute",
			"Channel",
			"Master",
			"DesiredMute",
			muted,
		)
		return true, err
	case "pause":
		_, err := engine.castInvokeCurrent(ctx, device, version, "Pause")
		return true, err
	case "resume":
		_, err := engine.castInvokeCurrent(ctx, device, version, "Play", "Speed", "1")
		return true, err
	case "seek":
		err := engine.castSeek(ctx, device, input.StartMS, version, seekVersion)
		return true, err
	default:
		return nil, errors.New("不支持的投屏操作")
	}
}
