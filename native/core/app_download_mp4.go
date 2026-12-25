package core

import (
	"encoding/binary"
	"io"
	"os"
)

func nativeDownloadMP4Valid(file string) bool {
	input, err := os.Open(file)
	if err != nil {
		return false
	}
	defer input.Close()
	info, err := input.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() < 32 {
		return false
	}
	var offset int64
	var fileType, movie, media bool
	var header [16]byte
	for boxes := 0; offset < info.Size() && boxes < 100000; boxes++ {
		if _, err := input.ReadAt(header[:8], offset); err != nil {
			return false
		}
		size := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		if size == 1 {
			if _, err := input.ReadAt(header[8:], offset+8); err != nil {
				return false
			}
			wide := binary.BigEndian.Uint64(header[8:])
			if wide > uint64(info.Size()-offset) {
				return false
			}
			size, headerSize = int64(wide), 16
		} else if size == 0 {
			size = info.Size() - offset
		}
		if size < headerSize || size > info.Size()-offset {
			return false
		}
		switch string(header[4:8]) {
		case "ftyp":
			fileType = size >= headerSize+8
		case "moov":
			movie = size > headerSize
		case "mdat":
			media = size > headerSize
		}
		offset += size
		if _, err := input.Seek(offset, io.SeekStart); err != nil {
			return false
		}
	}
	return offset == info.Size() && fileType && movie && media
}
