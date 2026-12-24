package core

import (
	"crypto/rand"
	"encoding/hex"
	"os"
	"path/filepath"
	"regexp"
)

var nativeInstallIDPattern = regexp.MustCompile(`^[0-9a-f]{32}$`)

func (engine *nativeEngine) installID() (string, error) {
	engine.installIDMu.Lock()
	defer engine.installIDMu.Unlock()
	path := filepath.Join(engine.directory, "install-id")
	if data, err := os.ReadFile(path); err == nil && nativeInstallIDPattern.Match(data) {
		return string(data), nil
	}
	buffer := make([]byte, 16)
	if _, err := rand.Read(buffer); err != nil {
		return "", err
	}
	id := hex.EncodeToString(buffer)
	if err := writeNativeCacheFile(path, []byte(id)); err != nil {
		return "", err
	}
	return id, nil
}
