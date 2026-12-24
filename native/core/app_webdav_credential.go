package core

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"sync"
)

const (
	webDavCredentialKeySize = 32
	webDavCredentialMaxSize = 4096
)

var (
	webDavCredentialMagic = []byte("WYKDJ-WEBDAV-1\x00")
	webDavCredentialMu    sync.Mutex
)

func (engine *nativeEngine) webDavCredential(command, credential string) (map[string]string, error) {
	webDavCredentialMu.Lock()
	defer webDavCredentialMu.Unlock()

	file := filepath.Join(engine.directory, "webdav-credentials")
	keyFile := filepath.Join(engine.directory, "webdav-credentials.key")
	switch command {
	case "get":
		value, err := webDavReadCredential(file, keyFile)
		if err != nil {
			return nil, err
		}
		return map[string]string{"credential": value}, nil
	case "save":
		if len(credential) > webDavCredentialMaxSize {
			return nil, errors.New("WebDAV 密码过长")
		}
		if err := os.MkdirAll(engine.directory, 0700); err != nil {
			return nil, err
		}
		if err := webDavWriteCredential(file, keyFile, credential); err != nil {
			return nil, err
		}
		return map[string]string{"credential": ""}, nil
	case "delete":
		if err := os.Remove(file); err != nil && !os.IsNotExist(err) {
			return nil, err
		}
		if err := os.Remove(keyFile); err != nil && !os.IsNotExist(err) {
			return nil, err
		}
		return map[string]string{"credential": ""}, nil
	default:
		return nil, errors.New("不支持的 WebDAV 凭据操作")
	}
}

func webDavReadCredential(file, keyFile string) (string, error) {
	data, err := os.ReadFile(file)
	if os.IsNotExist(err) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if len(data) > webDavCredentialMaxSize+1024 {
		return "", errors.New("WebDAV 凭据文件无效")
	}
	if !bytes.HasPrefix(data, webDavCredentialMagic) {
		if len(data) > webDavCredentialMaxSize {
			return "", errors.New("WebDAV 凭据文件无效")
		}
		credential := string(data)
		if err := os.MkdirAll(filepath.Dir(file), 0700); err != nil {
			return "", err
		}
		if err := webDavWriteCredential(file, keyFile, credential); err != nil {
			return "", err
		}
		return credential, nil
	}
	key, err := webDavCredentialKey(keyFile, false)
	if err != nil {
		return "", err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	payload := data[len(webDavCredentialMagic):]
	if len(payload) < gcm.NonceSize() {
		return "", errors.New("WebDAV 凭据文件无效")
	}
	plain, err := gcm.Open(nil, payload[:gcm.NonceSize()], payload[gcm.NonceSize():], nil)
	if err != nil || len(plain) > webDavCredentialMaxSize {
		return "", errors.New("WebDAV 凭据文件无效")
	}
	return string(plain), nil
}

func webDavWriteCredential(file, keyFile, credential string) error {
	key, err := webDavCredentialKey(keyFile, true)
	if err != nil {
		return err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return err
	}
	payload := make([]byte, 0, len(webDavCredentialMagic)+len(nonce)+len(credential)+gcm.Overhead())
	payload = append(payload, webDavCredentialMagic...)
	payload = append(payload, nonce...)
	payload = gcm.Seal(payload, nonce, []byte(credential), nil)
	return nativeDownloadWrite(file, payload)
}

func webDavCredentialKey(file string, create bool) ([]byte, error) {
	data, err := os.ReadFile(file)
	if err == nil {
		if len(data) != webDavCredentialKeySize {
			return nil, errors.New("WebDAV 凭据密钥无效")
		}
		if err := os.Chmod(file, 0600); err != nil {
			return nil, err
		}
		return data, nil
	}
	if !os.IsNotExist(err) || !create {
		return nil, err
	}
	key := make([]byte, webDavCredentialKeySize)
	if _, err := rand.Read(key); err != nil {
		return nil, err
	}
	if err := nativeDownloadWrite(file, key); err != nil {
		return nil, err
	}
	return key, nil
}
