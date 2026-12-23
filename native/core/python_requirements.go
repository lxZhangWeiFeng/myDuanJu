package core

import (
	"archive/zip"
	"context"
	"slices"
	"strings"
)

const (
	pythonRequirementsVersion = 1
	pythonImportCount         = 128
	pythonImportNameBytes     = 128
)

type pythonImport struct {
	Name        string `json:"name"`
	Conditional bool   `json:"conditional,omitempty"`
}

type pythonRequirements struct {
	Version    int            `json:"version"`
	Imports    []pythonImport `json:"imports,omitempty"`
	Dynamic    bool           `json:"dynamic,omitempty"`
	Incomplete bool           `json:"incomplete,omitempty"`
}

func validPythonImportName(name string) bool {
	if name == "" || len(name) > pythonImportNameBytes {
		return false
	}
	absolute := strings.TrimLeft(name, ".")
	if absolute == "" {
		return true
	}
	for part := range strings.SplitSeq(absolute, ".") {
		if part == "" || !pythonWord(part) {
			return false
		}
	}
	return true
}

func validPythonRequirements(info *pythonRequirements) bool {
	if info == nil || info.Version != pythonRequirementsVersion || len(info.Imports) > pythonImportCount {
		return false
	}
	previous := ""
	for _, item := range info.Imports {
		if item.Name <= previous || !validPythonImportName(item.Name) {
			return false
		}
		previous = item.Name
	}
	return true
}

type pythonImportCollector struct {
	pythonRequirements
	positions map[string]int
}

func (c *pythonImportCollector) add(name string, conditional bool) {
	if !validPythonImportName(name) {
		c.Incomplete = true
		return
	}
	if i, ok := c.positions[name]; ok {
		c.Imports[i].Conditional = c.Imports[i].Conditional && conditional
		return
	}
	if len(c.Imports) == pythonImportCount {
		c.Incomplete = true
		return
	}
	if c.positions == nil {
		c.positions = make(map[string]int)
	}
	c.positions[name] = len(c.Imports)
	c.Imports = append(c.Imports, pythonImport{Name: strings.Clone(name), Conditional: conditional})
}

func (c *pythonImportCollector) result() *pythonRequirements {
	c.Version = pythonRequirementsVersion
	slices.SortFunc(c.Imports, func(a, b pythonImport) int { return strings.Compare(a.Name, b.Name) })
	return &c.pythonRequirements
}

func pythonTokenPath(tokens pythonTokens) string {
	var name strings.Builder
	for _, token := range tokens {
		if name.Len()+len(token.text) > pythonImportNameBytes {
			return ""
		}
		name.WriteString(token.text)
	}
	return name.String()
}

func (ts pythonTokens) importStatement() bool {
	names := ts[1:]
	from := ts[0].text == "from"
	parenthesized := false
	if from {
		var source pythonTokens
		source, names = names.cut("import")
		if !source.importSource() || source[0].text == "__future__" {
			return false
		}
		if len(names) == 1 && names[0].text == "*" {
			return true
		}
		parenthesized = len(names) > 2 && names[0].text == "(" && names[0].span == len(names)
		if parenthesized {
			names = names[1 : len(names)-1]
		}
	}
	for len(names) > 0 {
		name, rest := names.cut(",")
		path, alias := name.cut("as")
		if !path.dottedName() || from && len(path) != 1 {
			return false
		}
		if alias != nil {
			if len(alias) != 1 || !pythonBindingName(alias[0].text) {
				return false
			}
		} else if !pythonBindingName(path[0].text) {
			return false
		}
		if len(rest) == 0 {
			return rest == nil || parenthesized
		}
		names = rest
	}
	return false
}

func (ts pythonTokens) importSource() bool {
	i := 0
	for i < len(ts) && (ts[i].text == "." || ts[i].text == "...") {
		i++
	}
	return i > 0 && i == len(ts) || ts[i:].dottedName()
}

func (ts pythonTokens) dottedName() bool {
	if len(ts)%2 == 0 {
		return false
	}
	for i, t := range ts {
		if i%2 == 0 && !pythonWord(t.text) || i%2 == 1 && t.text != "." {
			return false
		}
	}
	return true
}

func (c *pythonImportCollector) collect(indent int, line pythonTokens) {
	for i, token := range line {
		if token.text != "__import__" && token.text != "import_module" || i+1 == len(line) || line[i+1].text != "(" {
			continue
		}
		c.Dynamic = true
		end := i + 1 + line[i+1].span
		arg, _ := line[i+2 : end-1].cut(",")
		arg = arg.unwrap()
		if len(arg) > 0 && pythonLiteral(arg) == "str" {
			name := pythonJoinedString(arg)
			if !strings.HasPrefix(name, ".") && validPythonImportName(name) {
				c.add(name, true)
			}
		}
	}
	conditional := indent > 0
	switch line[0].text {
	case "class", "def", "async", "if", "elif", "else", "for", "while", "try", "except", "finally", "with", "match", "case":
		header, _ := line.cut(";")
		conditional = conditional || header.expressionSeparator(":") >= 0
	}
	for len(line) > 0 {
		var statement pythonTokens
		statement, line = line.cut(";")
		at := statement.index("import")
		if at < 0 {
			continue
		}
		if from := statement[:at].index("from"); from >= 0 {
			c.add(pythonTokenPath(statement[from+1:at]), conditional)
			continue
		}
		for names := statement[at+1:]; len(names) > 0; {
			var item pythonTokens
			item, names = names.cut(",")
			name, _ := item.cut("as")
			c.add(pythonTokenPath(name), conditional)
		}
	}
}

func scanPythonRequirements(ctx context.Context, script []byte) (*pythonRequirements, error) {
	lex := pythonLexer{rest: pythonSourceText(script)}
	var imports pythonImportCollector
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		indent, line, err := lex.next()
		if err != nil {
			imports.Incomplete = true
			break
		}
		if len(line) == 0 {
			break
		}
		imports.collect(indent, line)
	}
	return imports.result(), nil
}

type pythonImportStatus string

const (
	pythonImportProvided  pythonImportStatus = "provided"
	pythonImportBridge    pythonImportStatus = "bridge"
	pythonImportShared    pythonImportStatus = "shared"
	pythonImportMissing   pythonImportStatus = "missing"
	pythonImportRelative  pythonImportStatus = "relative"
	pythonImportUnchecked pythonImportStatus = "unchecked"
)

type pythonRequirementStatus struct {
	pythonImport
	Status pythonImportStatus `json:"status"`
}

type pythonCompatibility struct {
	RuntimeVersion string                    `json:"runtimeVersion"`
	InventoryReady bool                      `json:"inventoryReady"`
	Imports        []pythonRequirementStatus `json:"imports,omitempty"`
	Dynamic        bool                      `json:"dynamic,omitempty"`
	Incomplete     bool                      `json:"incomplete,omitempty"`
}

type pythonImportInventory map[string]pythonImportStatus

var pythonBuiltinImports = strings.Fields(`
_abc _ast _asyncio _bisect _blake2 _codecs _codecs_cn _codecs_hk _codecs_iso2022 _codecs_jp _codecs_kr _codecs_tw
_collections _contextvars _csv _datetime _elementtree _functools _heapq _hmac _imp _io _json _locale _lsprof _math_integer
_md5 _multibytecodec _opcode _operator _pickle _queue _random _sha1 _sha2 _sha3 _signal _socket _sre _stat _statistics
_string _struct _suggestions _symtable _sysconfig _testbuffer _testcapi _testclinic _testclinic_limited _testinternalcapi
_testlimitedcapi _thread _tokenize _tracemalloc _types _typing _warnings _weakref _xxtestfuzz _zoneinfo
array atexit binascii builtins cmath errno faulthandler gc itertools marshal math posix pyexpat select sys time unicodedata xxsubtype
_frozen_importlib _frozen_importlib_external __hello_alias__ __hello_only__ __phello_alias__ __phello_alias__.spam os.path
`)

var pythonBridgeImports = strings.Fields(`base base.spider requests requests.exceptions zlib Crypto Crypto.Cipher Crypto.Cipher.AES Crypto.Util Crypto.Util.Padding`)

func archivePythonImports(archive *zip.Reader) pythonImportInventory {
	majorMinor := pythonVersion[:strings.LastIndexByte(pythonVersion, '.')]
	prefix := "lib/python" + majorMinor + "/"
	inventory := make(pythonImportInventory)
	for _, file := range archive.File {
		name, ok := strings.CutPrefix(file.Name, prefix)
		if !ok || !strings.HasSuffix(name, ".py") || strings.HasPrefix(name, "site-packages/") || strings.HasPrefix(name, "lib-dynload/") {
			continue
		}
		name = strings.TrimSuffix(name, ".py")
		for name != "" {
			module := strings.ReplaceAll(name, "/", ".")
			if validPythonImportName(module) {
				inventory[module] = pythonImportProvided
			}
			at := strings.LastIndexByte(name, '/')
			if at < 0 {
				break
			}
			name = name[:at]
		}
	}
	return inventory
}

func pythonBaseImportInventory(archive *zip.Reader) pythonImportInventory {
	inventory := archivePythonImports(archive)
	for _, name := range pythonBuiltinImports {
		inventory[name] = pythonImportProvided
	}
	for _, name := range pythonBridgeImports {
		inventory[name] = pythonImportBridge
	}
	return inventory
}

func (d *Downloader) pythonBaseInventory() (pythonImportInventory, error) {
	file, err := d.openPython()
	if err != nil {
		return nil, err
	}
	defer file.Close()
	archive, err := zip.NewReader(file, pythonBytes)
	if err != nil {
		return nil, errPythonInvalid
	}
	return pythonBaseImportInventory(archive), nil
}

func (inventory pythonImportInventory) check(requirements *pythonRequirements) *pythonCompatibility {
	result := &pythonCompatibility{
		RuntimeVersion: pythonVersion,
		InventoryReady: inventory != nil,
		Dynamic:        requirements.Dynamic,
		Incomplete:     requirements.Incomplete,
	}
	for _, item := range requirements.Imports {
		status := pythonImportUnchecked
		if strings.HasPrefix(item.Name, ".") {
			status = pythonImportRelative
		} else if inventory != nil {
			status = inventory[item.Name]
			if status == "" {
				status = pythonImportMissing
			}
		}
		result.Imports = append(result.Imports, pythonRequirementStatus{pythonImport: item, Status: status})
	}
	return result
}
