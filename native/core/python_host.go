//go:build !ios

package core

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"crypto/aes"
	"crypto/cipher"
	"encoding/binary"
	"errors"
	"hash/adler32"
	"hash/crc32"
	"io"
	"slices"
)

const (
	pythonHostOpLimit = 512
	pythonHostBytes   = 8 << 20
)

var errPythonHostSize = errors.New("Python 宿主运算数据超过 8 MiB")

type pythonHostOp struct {
	Op        string `json:"op"`
	Data      []byte `json:"data"`
	Value     uint32 `json:"value"`
	Level     int    `json:"level"`
	WBits     int    `json:"wbits"`
	Continued bool   `json:"continued"`
	Final     bool   `json:"final"`
	Size      uint32 `json:"size"`
	Mode      int    `json:"mode"`
	Key       []byte `json:"key"`
	IV        []byte `json:"iv"`
	AAD       []byte `json:"aad"`
	Decrypt   bool   `json:"decrypt"`
}

type pythonHostReply struct {
	Data   []byte `json:"data,omitempty"`
	Value  uint32 `json:"value"`
	EOF    bool   `json:"eof"`
	Unused int    `json:"unused"`
	Error  string `json:"error,omitempty"`
}

func (op *pythonHostOp) run() pythonHostReply {
	var reply pythonHostReply
	var err error
	if len(op.Data)+len(op.Key)+len(op.IV)+len(op.AAD) > pythonHostBytes {
		return pythonHostReply{Error: errPythonHostSize.Error()}
	}
	switch op.Op {
	case "crc32":
		reply.Value = crc32.Update(op.Value, crc32.IEEETable, op.Data)
	case "adler32":
		reply.Value = pythonAdler32(op.Value, op.Data)
	case "compress":
		reply, err = op.compress()
	case "decompress":
		reply, err = op.decompress()
	case "aes":
		reply.Data, err = op.aes()
	default:
		err = errors.New("不支持的 Python 宿主运算")
	}
	if len(reply.Data) > pythonHostBytes {
		err = errPythonHostSize
	}
	if err != nil {
		return pythonHostReply{Error: err.Error()}
	}
	return reply
}

func pythonAdler32(seed uint32, data []byte) uint32 {
	const mod = 65521
	sum := adler32.Checksum(data)
	delta := (seed&0xffff + mod - 1) % mod
	a := (sum&0xffff + delta) % mod
	b := (uint64(sum>>16) + uint64(seed>>16) + uint64(delta)*uint64(len(data))) % mod
	return uint32(b)<<16 | a
}

type pythonCompressor interface {
	io.WriteCloser
	Flush() error
}

func (op *pythonHostOp) compress() (pythonHostReply, error) {
	var buf bytes.Buffer
	var writer pythonCompressor
	var err error
	var header int
	level := op.Level
	if level < -1 || level > 9 {
		return pythonHostReply{}, errors.New("压缩级别无效")
	}
	window := op.WBits
	if window < 0 {
		window = -window
	} else if window > 15 {
		window -= 16
	}
	if window < 9 || window > 15 {
		return pythonHostReply{}, errors.New("压缩窗口无效")
	}
	if window < 15 && level != 0 {
		level = flate.HuffmanOnly
	}
	switch {
	case op.WBits < 0:
		writer, err = flate.NewWriter(&buf, level)
	case op.WBits > 15:
		header = 10
		writer, err = gzip.NewWriterLevel(&buf, level)
	default:
		header = 2
		writer, err = zlib.NewWriterLevel(&buf, level)
	}
	if err != nil {
		return pythonHostReply{}, err
	}
	if _, err = writer.Write(op.Data); err != nil {
		return pythonHostReply{}, err
	}
	if op.Final {
		err = writer.Close()
	} else {
		err = writer.Flush()
	}
	if err != nil {
		return pythonHostReply{}, err
	}
	out := buf.Bytes()
	if op.Continued {
		out = out[header:]
	} else if header == 2 && window < 15 {
		cmf := uint16(window-8)<<12 | 8<<8
		binary.BigEndian.PutUint16(out, cmf+31-cmf%31)
	}
	checksum := op.Value
	if op.WBits > 15 {
		checksum = crc32.Update(checksum, crc32.IEEETable, op.Data)
		if op.Final && op.Continued {
			binary.LittleEndian.PutUint32(out[len(out)-8:], checksum)
			binary.LittleEndian.PutUint32(out[len(out)-4:], op.Size+uint32(len(op.Data)))
		}
	} else if op.WBits > 0 {
		checksum = pythonAdler32(checksum, op.Data)
		if op.Final && op.Continued {
			binary.BigEndian.PutUint32(out[len(out)-4:], checksum)
		}
	}
	return pythonHostReply{Data: out, Value: checksum}, nil
}

func (op *pythonHostOp) decompress() (pythonHostReply, error) {
	src := bytes.NewReader(op.Data)
	wbits := op.WBits
	if wbits >= 41 && wbits <= 47 {
		wbits -= 32
		if bytes.HasPrefix(op.Data, []byte{0x1f, 0x8b}) {
			wbits += 16
		}
	}
	var reader io.ReadCloser
	var err error
	switch {
	case wbits >= -15 && wbits <= -9:
		reader = flate.NewReader(src)
	case wbits >= 9 && wbits <= 15:
		reader, err = zlib.NewReader(src)
	case wbits >= 25 && wbits <= 31:
		var r *gzip.Reader
		r, err = gzip.NewReader(src)
		if err == nil {
			r.Multistream(false)
			reader = r
		}
	default:
		return pythonHostReply{}, errors.New("解压窗口无效")
	}
	var out []byte
	if err == nil {
		defer reader.Close()
		out, err = io.ReadAll(io.LimitReader(reader, pythonHostBytes+1))
	}
	if err == io.ErrUnexpectedEOF || err == io.EOF {
		return pythonHostReply{Data: out}, nil
	}
	return pythonHostReply{Data: out, EOF: err == nil, Unused: src.Len()}, err
}

func (op *pythonHostOp) aes() ([]byte, error) {
	block, err := aes.NewCipher(op.Key)
	if err != nil {
		return nil, err
	}
	data := op.Data
	if (op.Mode == 1 || op.Mode == 2) && len(data)%aes.BlockSize != 0 {
		return nil, errors.New("AES 数据未按块对齐")
	}
	if (op.Mode == 2 || op.Mode == 6) && len(op.IV) != aes.BlockSize {
		return nil, errors.New("AES 初始向量长度无效")
	}
	switch op.Mode {
	case 1:
		crypt := block.Encrypt
		if op.Decrypt {
			crypt = block.Decrypt
		}
		for chunk := range slices.Chunk(data, aes.BlockSize) {
			crypt(chunk, chunk)
		}
	case 2:
		mode := cipher.NewCBCEncrypter
		if op.Decrypt {
			mode = cipher.NewCBCDecrypter
		}
		mode(block, op.IV).CryptBlocks(data, data)
	case 6:
		cipher.NewCTR(block, op.IV).XORKeyStream(data, data)
	case 11:
		if len(op.IV) == 0 || len(op.IV) > 256 {
			return nil, errors.New("GCM nonce 长度无效")
		}
		aead, err := cipher.NewGCMWithNonceSize(block, len(op.IV))
		if err != nil {
			return nil, err
		}
		if op.Decrypt {
			return aead.Open(nil, op.IV, data, op.AAD)
		}
		return aead.Seal(nil, op.IV, data, op.AAD), nil
	default:
		return nil, errors.New("不支持的 AES 模式")
	}
	return data, nil
}
