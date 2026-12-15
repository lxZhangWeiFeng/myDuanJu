package core

import (
	"context"
	"errors"
)

type pythonVM struct{}

func (*pythonVM) close()                    {}
func (*pythonVM) releaseOtherSource(string) {}
func (*Downloader) callPython(context.Context, *jsProvider, []byte, string, []any, any) error {
	return errors.New("iOS 暂不支持 Python 站源")
}
