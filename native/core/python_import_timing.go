package core

import (
	"context"
	"fmt"
	"strings"
	"time"
)

type pythonTimingKey struct{}

type pythonImportTiming struct {
	last   time.Time
	phases strings.Builder
}

func (d *Downloader) timePythonImport(ctx context.Context) (context.Context, func()) {
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	if d.diagnostics == nil || d.incognitoMode() != "off" || mode != "" && mode != "off" {
		return ctx, func() {}
	}
	start := time.Now()
	timing := &pythonImportTiming{last: start}
	return context.WithValue(ctx, pythonTimingKey{}, timing), func() {
		elapsed := time.Since(start)
		if elapsed < time.Second || d.incognitoMode() != "off" {
			return
		}
		d.recordDiagnostic(diagnosticEvent{
			Level: "info", Event: "python_import_slow",
			Message: fmt.Sprintf("total=%dms%s", elapsed.Milliseconds(), timing.phases.String()),
		})
	}
}

func markPythonImport(ctx context.Context, phase string) {
	if timing, _ := ctx.Value(pythonTimingKey{}).(*pythonImportTiming); timing != nil {
		now := time.Now()
		fmt.Fprintf(&timing.phases, " %s=%dms", phase, now.Sub(timing.last).Milliseconds())
		timing.last = now
	}
}
