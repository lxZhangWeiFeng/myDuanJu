package core

import "context"

type pythonVM struct{}

func (*pythonRuntime) changePythonDependencies(context.Context, func() error) error {
	return errPythonUnsupported
}

func (*Downloader) precompilePython(context.Context) {}
func (*pythonVM) close()                             {}
func (*pythonVM) releaseOtherSource(string)          {}
func (*Downloader) callPython(context.Context, *jsProvider, []byte, string, []any, any) error {
	return errPythonUnsupported
}
