package core

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"io/fs"
	"net/textproto"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
)

const (
	pythonWheelBytes       = 8 << 20
	pythonWheelExpanded    = 32 << 20
	pythonWheelEntries     = 4096
	pythonWheelHeaderBytes = 64 << 10
)

var (
	pythonDistributionName = regexp.MustCompile(`^[a-zA-Z0-9](?:[a-zA-Z0-9_.-]{0,62}[a-zA-Z0-9])?$`)
	pythonNameSeparators   = regexp.MustCompile(`[-_.]+`)
	pythonDistributionVer  = regexp.MustCompile(`^[0-9][a-zA-Z0-9_.!+]{0,79}$`)
	pythonWheelBuildTag    = regexp.MustCompile(`^[0-9][a-zA-Z0-9_]{0,39}$`)

	errPythonWheelFormat = errors.New("Python wheel 文件或元数据无效")
	errPythonWheelTag    = errors.New("仅支持与当前沙箱兼容的纯 Python wheel，不支持原生扩展或源码包")
	errPythonWheelLayout = errors.New("Python wheel 含不支持的文件布局或安装脚本入口")
	errPythonWheelLarge  = errors.New("Python wheel 超过体积或文件数量限制")
)

type pythonDependencyInfo struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Version        string   `json:"version,omitempty"`
	SHA256         string   `json:"sha256,omitempty"`
	Bytes          int      `json:"bytes,omitempty"`
	Imports        []string `json:"imports,omitempty"`
	RequiresPython string   `json:"requiresPython,omitempty"`
	Requires       []string `json:"requires,omitempty"`
	RequiresCount  int      `json:"requiresCount,omitempty"`
	Error          string   `json:"error,omitempty"`
}

type pythonWheel struct {
	info    pythonDependencyInfo
	archive *zip.Reader
	imports map[string]bool
	roots   map[string]bool
}

func pythonDependencyID(name string) string {
	if !pythonDistributionName.MatchString(name) {
		return ""
	}
	return pythonNameSeparators.ReplaceAllString(strings.ToLower(name), "-")
}

func compatiblePythonWheelTag(python, abi, platform string) bool {
	if abi != "none" || platform != "any" {
		return false
	}
	minor, _ := strconv.Atoi(strings.Split(pythonVersion, ".")[1])
	for tag := range strings.SplitSeq(python, ".") {
		if tag == "py3" {
			return true
		}
		if suffix, ok := strings.CutPrefix(tag, "py3"); ok {
			if n, err := strconv.Atoi(suffix); err == nil && strconv.Itoa(n) == suffix && n >= 0 && n <= minor {
				return true
			}
		}
	}
	return false
}

func pythonWheelFilename(name string) (id, version string) {
	if len(name) > 256 || !strings.HasSuffix(name, ".whl") {
		return "", ""
	}
	parts := strings.Split(strings.TrimSuffix(name, ".whl"), "-")
	if len(parts) != 5 && len(parts) != 6 || len(parts) == 6 && !pythonWheelBuildTag.MatchString(parts[2]) {
		return "", ""
	}
	at := len(parts) - 3
	if !pythonDistributionVer.MatchString(parts[1]) || !compatiblePythonWheelTag(parts[at], parts[at+1], parts[at+2]) {
		return "", ""
	}
	return pythonDependencyID(parts[0]), parts[1]
}

func checkPythonWheelPath(file *zip.File) (string, error) {
	name := strings.TrimSuffix(file.Name, "/")
	if name == "." || !fs.ValidPath(name) || len(name) > 256 || strings.Count(name, "/") > 20 ||
		strings.ContainsAny(name, "\\:") || strings.ContainsFunc(name, unicode.IsControl) {
		return "", errPythonWheelLayout
	}
	if file.Mode().IsDir() != strings.HasSuffix(file.Name, "/") || !file.Mode().IsDir() && !file.Mode().IsRegular() {
		return "", errPythonWheelLayout
	}
	root, _, _ := strings.Cut(strings.ToLower(name), "/")
	base := path.Base(strings.ToLower(name))
	if strings.HasSuffix(root, ".data") || root == "__pycache__" || strings.Contains(base, ".so.") {
		return "", errPythonWheelLayout
	}
	switch path.Ext(base) {
	case ".pth", ".egg-link", ".pyc", ".pyo":
		return "", errPythonWheelLayout
	case ".so", ".pyd", ".dll", ".dylib", ".wasm", ".exe", ".a", ".lib", ".o":
		return "", errPythonWheelTag
	}
	return name, nil
}

func pythonWheelMetadata(file *zip.File) (textproto.MIMEHeader, error) {
	if file == nil || !file.Mode().IsRegular() {
		return nil, errPythonWheelFormat
	}
	reader, err := file.Open()
	if err != nil {
		return nil, errPythonWheelFormat
	}
	defer reader.Close()
	limited := &io.LimitedReader{R: reader, N: pythonWheelHeaderBytes}
	header, err := textproto.NewReader(bufio.NewReader(limited)).ReadMIMEHeader()
	if limited.N == 0 || err != nil && !errors.Is(err, io.EOF) {
		return nil, errPythonWheelFormat
	}
	return header, nil
}

func (wheel *pythonWheel) addImport(name string) {
	if !strings.HasSuffix(name, ".py") {
		return
	}
	module := strings.TrimSuffix(name, ".py")
	if strings.HasSuffix(module, "/__init__") {
		module = strings.TrimSuffix(module, "/__init__")
	}
	var dotted strings.Builder
	for part := range strings.SplitSeq(module, "/") {
		if part == "" || !pythonWord(part) || dotted.Len()+len(part)+1 > pythonImportNameBytes {
			break
		}
		if dotted.Len() > 0 {
			dotted.WriteByte('.')
		}
		dotted.WriteString(part)
		wheel.imports[dotted.String()] = true
	}
}

func inspectPythonWheel(raw []byte, digest string) (*pythonWheel, error) {
	if len(raw) == 0 || len(raw) > pythonWheelBytes {
		return nil, errPythonWheelLarge
	}
	archive, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, errPythonWheelFormat
	}
	if len(archive.File) > pythonWheelEntries {
		return nil, errPythonWheelLarge
	}
	wheel := &pythonWheel{archive: archive, imports: make(map[string]bool), roots: make(map[string]bool)}
	files := make(map[string]*zip.File, len(archive.File))
	var distInfo string
	var expanded uint64
	for _, file := range archive.File {
		name, err := checkPythonWheelPath(file)
		if err != nil {
			return nil, err
		}
		key := strings.ToLower(name)
		if files[key] != nil || file.Method != zip.Store && file.Method != zip.Deflate {
			return nil, errPythonWheelLayout
		}
		files[key] = file
		if file.UncompressedSize64 > pythonWheelExpanded-expanded {
			return nil, errPythonWheelLarge
		}
		expanded += file.UncompressedSize64
		root, _, nested := strings.Cut(name, "/")
		if strings.HasSuffix(root, ".dist-info") && (nested || file.Mode().IsDir()) {
			if distInfo != "" && distInfo != root {
				return nil, errPythonWheelFormat
			}
			distInfo = root
			continue
		}
		if file.Mode().IsRegular() {
			wheel.addImport(name)
		}
		if nested || file.Mode().IsDir() {
			if pythonWord(root) {
				wheel.roots[strings.ToLower(root)] = true
			}
		} else if stem, ok := strings.CutSuffix(root, ".py"); ok && stem != "" && pythonWord(stem) {
			wheel.roots[strings.ToLower(stem)] = true
		}
	}
	for filename := range files {
		for dir := path.Dir(filename); dir != "."; dir = path.Dir(dir) {
			if parent := files[dir]; parent != nil && !parent.Mode().IsDir() {
				return nil, errPythonWheelLayout
			}
		}
	}
	if distInfo == "" {
		return nil, errPythonWheelFormat
	}
	key := strings.ToLower(distInfo)
	wheelFile, metadataFile := files[key+"/wheel"], files[key+"/metadata"]
	if wheelFile == nil || metadataFile == nil || wheelFile.Name != distInfo+"/WHEEL" || metadataFile.Name != distInfo+"/METADATA" {
		return nil, errPythonWheelFormat
	}
	layout, err := pythonWheelMetadata(wheelFile)
	if err != nil {
		return nil, err
	}
	compatible := false
	for _, tag := range layout.Values("Tag") {
		parts := strings.Split(tag, "-")
		if len(parts) != 3 || parts[1] != "none" || parts[2] != "any" {
			return nil, errPythonWheelTag
		}
		compatible = compatible || compatiblePythonWheelTag(parts[0], parts[1], parts[2])
	}
	if !compatible || layout.Get("Wheel-Version") != "1.0" || !strings.EqualFold(layout.Get("Root-Is-Purelib"), "true") {
		return nil, errPythonWheelTag
	}
	metadata, err := pythonWheelMetadata(metadataFile)
	if err != nil {
		return nil, err
	}
	name, version := metadata.Get("Name"), metadata.Get("Version")
	id := pythonDependencyID(name)
	dist, declaredVersion, valid := strings.Cut(strings.TrimSuffix(distInfo, ".dist-info"), "-")
	if !valid || id == "" || pythonDependencyID(dist) != id || !pythonDistributionVer.MatchString(version) ||
		!strings.EqualFold(version, declaredVersion) {
		return nil, errPythonWheelFormat
	}
	wheel.info = pythonDependencyInfo{ID: id, Name: name, Version: version, SHA256: digest, Bytes: len(raw),
		RequiresPython: Truncate(metadata.Get("Requires-Python"), 128), RequiresCount: len(metadata.Values("Requires-Dist"))}
	for module := range wheel.imports {
		if !strings.ContainsRune(module, '.') {
			wheel.info.Imports = append(wheel.info.Imports, module)
		}
	}
	slices.Sort(wheel.info.Imports)
	for i, requirement := range metadata.Values("Requires-Dist") {
		if i == 32 {
			break
		}
		wheel.info.Requires = append(wheel.info.Requires, Truncate(requirement, 200))
	}
	return wheel, nil
}

func (wheel *pythonWheel) verifyContents(ctx context.Context) error {
	for _, file := range wheel.archive.File {
		if err := ctx.Err(); err != nil {
			return err
		}
		if file.Mode().IsDir() {
			continue
		}
		reader, err := file.Open()
		if err != nil {
			return errPythonWheelFormat
		}
		n, err := io.Copy(io.Discard, io.LimitReader(reader, int64(file.UncompressedSize64)+1))
		reader.Close()
		if err != nil || uint64(n) != file.UncompressedSize64 {
			return errPythonWheelFormat
		}
	}
	return nil
}
