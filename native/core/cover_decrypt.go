package core

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
)

type CoverDecrypt struct {
	Type    string `json:"type"`
	Key     string `json:"key"`
	IV      string `json:"iv,omitempty"`
	Padding string `json:"padding,omitempty"`
	Limit   int    `json:"limit,omitempty"`

	block    cipher.Block
	keyBytes []byte
	ivBytes  []byte
}

type CoverDecryptList []CoverDecrypt

func (list *CoverDecryptList) UnmarshalJSON(raw []byte) error {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		*list = nil
		return nil
	}
	switch trimmed[0] {
	case '{':
		var item CoverDecrypt
		if err := json.Unmarshal(trimmed, &item); err != nil {
			return err
		}
		*list = CoverDecryptList{item}
		return nil
	case '[':
		var items []CoverDecrypt
		if err := json.Unmarshal(trimmed, &items); err != nil {
			return err
		}
		if len(items) == 0 {
			return errors.New("coverDecrypt 不能为空数组")
		}
		*list = CoverDecryptList(items)
		return nil
	default:
		return errors.New("coverDecrypt 须为对象或对象数组")
	}
}

const (
	coverDecryptMaxRules     = 4
	coverDecryptMaxXORKeyLen = 256
	coverDecryptDefaultText  = 4096
)

var coverDecryptBlockCache = struct {
	sync.RWMutex
	blocks map[string]cipher.Block
}{blocks: map[string]cipher.Block{}}

func cachedCoverAESBlock(key []byte) (cipher.Block, error) {
	id := string(key)
	coverDecryptBlockCache.RLock()
	block, ok := coverDecryptBlockCache.blocks[id]
	coverDecryptBlockCache.RUnlock()
	if ok {
		return block, nil
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	coverDecryptBlockCache.Lock()
	if len(coverDecryptBlockCache.blocks) >= 64 {
		clear(coverDecryptBlockCache.blocks)
	}
	coverDecryptBlockCache.blocks[id] = block
	coverDecryptBlockCache.Unlock()
	return block, nil
}

func prepareCoverDecrypt(decrypt *CoverDecrypt) error {
	if decrypt == nil {
		return errors.New("coverDecrypt 项无效")
	}
	if decrypt.Limit < 0 {
		return errors.New("coverDecrypt.limit 不能为负数")
	}
	switch decrypt.Type {
	case "aes-cbc":
		key, err := hex.DecodeString(decrypt.Key)
		if err != nil || (len(key) != 16 && len(key) != 24 && len(key) != 32) {
			return errors.New("coverDecrypt.key 须为 16、24 或 32 字节的十六进制字符串")
		}
		iv, err := hex.DecodeString(decrypt.IV)
		if err != nil || len(iv) != aes.BlockSize {
			return errors.New("coverDecrypt.iv 须为 16 字节的十六进制字符串")
		}
		if decrypt.Padding != "" && decrypt.Padding != "pkcs7" && decrypt.Padding != "none" {
			return fmt.Errorf("coverDecrypt.padding 只支持 pkcs7 或 none，不支持 %q", decrypt.Padding)
		}
		if decrypt.Limit != 0 {
			return errors.New("coverDecrypt 为 aes-cbc 时不支持 limit")
		}
		block, err := cachedCoverAESBlock(key)
		if err != nil {
			return err
		}
		decrypt.block = block
		decrypt.keyBytes = key
		decrypt.ivBytes = iv
		return nil
	case "aes-ecb":
		key, err := hex.DecodeString(decrypt.Key)
		if err != nil || (len(key) != 16 && len(key) != 24 && len(key) != 32) {
			return errors.New("coverDecrypt.key 须为 16、24 或 32 字节的十六进制字符串")
		}
		if decrypt.IV != "" {
			return errors.New("coverDecrypt 为 aes-ecb 时不能声明 iv")
		}
		if decrypt.Padding != "" && decrypt.Padding != "none" && decrypt.Padding != "pkcs7" {
			return fmt.Errorf("coverDecrypt.padding 只支持 none 或 pkcs7，不支持 %q", decrypt.Padding)
		}
		if decrypt.Limit != 0 {
			return errors.New("coverDecrypt 为 aes-ecb 时不支持 limit")
		}
		block, err := cachedCoverAESBlock(key)
		if err != nil {
			return err
		}
		decrypt.block = block
		decrypt.keyBytes = key
		decrypt.ivBytes = nil
		return nil
	case "xor":
		key, err := hex.DecodeString(decrypt.Key)
		if err != nil || len(key) == 0 || len(key) > coverDecryptMaxXORKeyLen {
			return fmt.Errorf("coverDecrypt.key 须为 1 到 %d 字节的十六进制字符串", coverDecryptMaxXORKeyLen)
		}
		if decrypt.IV != "" {
			return errors.New("coverDecrypt 为 xor 时不能声明 iv")
		}
		if decrypt.Padding != "" {
			return errors.New("coverDecrypt 为 xor 时不能声明 padding")
		}
		decrypt.block = nil
		decrypt.keyBytes = key
		decrypt.ivBytes = nil
		return nil
	case "text-xor":
		key, err := hex.DecodeString(decrypt.Key)
		if err != nil || len(key) != 1 {
			return errors.New("coverDecrypt 为 text-xor 时 key 须为 1 字节的十六进制字符串")
		}
		if decrypt.IV != "" {
			return errors.New("coverDecrypt 为 text-xor 时不能声明 iv")
		}
		if decrypt.Padding != "" {
			return errors.New("coverDecrypt 为 text-xor 时不能声明 padding")
		}
		decrypt.block = nil
		decrypt.keyBytes = key
		decrypt.ivBytes = nil
		return nil
	default:
		return fmt.Errorf("coverDecrypt 只支持 aes-cbc、aes-ecb、xor 或 text-xor，不支持 %q", decrypt.Type)
	}
}

func validateCoverDecryptRules(rules []CoverDecrypt) error {
	if len(rules) == 0 {
		return nil
	}
	if len(rules) > coverDecryptMaxRules {
		return fmt.Errorf("coverDecrypt 最多声明 %d 条规则", coverDecryptMaxRules)
	}
	for index := range rules {
		if err := prepareCoverDecrypt(&rules[index]); err != nil {
			return err
		}
	}
	return nil
}

func nativeDecodeCoverWith(data []byte, decrypts []CoverDecrypt) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	for index := range decrypts {
		if image, ok := nativeDecodeDeclaredCover(data, &decrypts[index]); ok {
			return image
		}
	}
	return nativeDecodeCover(data)
}

func nativeDecodeDeclaredCover(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt == nil || len(data) == 0 {
		return nil, false
	}
	rule := *decrypt
	if err := prepareCoverDecrypt(&rule); err != nil {
		return nil, false
	}
	switch rule.Type {
	case "aes-cbc":
		return nativeDecodeDeclaredAESCBC(data, &rule)
	case "aes-ecb":
		return nativeDecodeDeclaredAESECB(data, &rule)
	case "xor":
		return nativeDecodeDeclaredXOR(data, &rule)
	case "text-xor":
		return nativeDecodeDeclaredTextXOR(data, &rule)
	default:
		return nil, false
	}
}

func nativeDecodeDeclaredAESCBC(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt.block == nil || len(decrypt.ivBytes) != aes.BlockSize {
		return nil, false
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) == 0 || len(encrypted)%aes.BlockSize != 0 {
		return nil, false
	}
	plain := make([]byte, len(encrypted))
	cipher.NewCBCDecrypter(decrypt.block, decrypt.ivBytes).CryptBlocks(plain, encrypted)
	if decrypt.Padding != "none" {
		if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
			plain = unpadded
		}
	}
	if !nativeIsCoverImage(plain) {
		return nil, false
	}
	return plain, true
}

func nativeDecodeDeclaredAESECB(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if decrypt.block == nil || len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, false
	}
	plain := make([]byte, len(data))
	for offset := 0; offset < len(data); offset += aes.BlockSize {
		decrypt.block.Decrypt(plain[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	if decrypt.Padding == "pkcs7" {
		if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
			plain = unpadded
		}
	}
	if !nativeIsCoverImage(plain) {
		return nil, false
	}
	return plain, true
}

func nativeDecodeDeclaredXOR(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if len(decrypt.keyBytes) == 0 || len(data) == 0 {
		return nil, false
	}
	plain := append([]byte(nil), data...)
	length := len(plain)
	if decrypt.Limit > 0 {
		length = min(length, decrypt.Limit)
	}
	for index := 0; index < length; index++ {
		plain[index] ^= decrypt.keyBytes[index%len(decrypt.keyBytes)]
	}
	if !nativeIsCoverImage(plain) {
		return nil, false
	}
	return plain, true
}

func nativeDecodeDeclaredTextXOR(data []byte, decrypt *CoverDecrypt) ([]byte, bool) {
	if len(data) < 16 || len(decrypt.keyBytes) != 1 {
		return nil, false
	}
	mask := decrypt.keyBytes[0]
	for index, char := range []byte("data:") {
		if data[index]^mask != char {
			return nil, false
		}
	}
	limit := decrypt.Limit
	if limit == 0 {
		limit = coverDecryptDefaultText
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(limit, len(decoded)); index++ {
		decoded[index] ^= mask
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}
