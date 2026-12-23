package core

import (
	"errors"
	"strings"
)

const (
	pythonMissingDependency = "python_dependency_missing"
	pythonImportFailed      = "python_import_failed"
	pythonNativeExtension   = "python_native_extension"
	pythonInvalidSyntax     = "python_syntax"
	pythonRuntimeMissing    = "python_runtime_missing"
	pythonRuntimeInvalid    = "python_runtime_invalid"
	pythonUnsupported       = "python_unsupported"
)

type pythonDiagnostic struct {
	Code       string `json:"code"`
	Dependency string `json:"dependency,omitempty"`
	revision   uint64
}

func (d pythonDiagnostic) isSourceIssue() bool {
	switch d.Code {
	case pythonMissingDependency, pythonImportFailed, pythonNativeExtension, pythonInvalidSyntax:
		return true
	default:
		return false
	}
}

type pythonFailure struct {
	diagnostic pythonDiagnostic
	message    string
}

func newPythonFailure(code, message string) *pythonFailure {
	return &pythonFailure{diagnostic: pythonDiagnostic{Code: code}, message: message}
}

func (err *pythonFailure) Error() string { return err.message }

func pythonErrorDiagnostic(err error) *pythonDiagnostic {
	var failure *pythonFailure
	if errors.As(err, &failure) {
		return &failure.diagnostic
	}
	return nil
}

func pythonExecutionError(message, code, dependency string) error {
	message = "Python 站源：" + Truncate(message, 512)
	failure := newPythonFailure(code, message)
	if !failure.diagnostic.isSourceIssue() {
		return errors.New(message)
	}
	if validPythonImportName(dependency) && !strings.HasPrefix(dependency, ".") {
		failure.diagnostic.Dependency = dependency
	}
	return failure
}
