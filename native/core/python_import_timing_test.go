package core

import (
	"context"
	"os"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestPythonImportTiming(t *testing.T) {
	d := &Downloader{diagnostics: newDiagnosticLog(t.TempDir())}
	synctest.Test(t, func(t *testing.T) {
		for _, mode := range []string{"off", "adult", "all"} {
			ctx, finish := d.timePythonImport(context.WithValue(t.Context(), nativeIncognitoKey{}, mode))
			time.Sleep(800 * time.Millisecond)
			markPythonImport(ctx, "queue")
			time.Sleep(400 * time.Millisecond)
			markPythonImport(ctx, "inspect")
			finish()
		}
		_, fast := d.timePythonImport(t.Context())
		fast()
		_, switched := d.timePythonImport(t.Context())
		time.Sleep(2 * time.Second)
		d.incognito.Store("all")
		switched()
	})
	raw, err := os.ReadFile(d.diagnostics.path)
	if err != nil || strings.Count(string(raw), "python_import_slow") != 1 || !strings.Contains(string(raw), "total=1200ms queue=800ms inspect=400ms") {
		t.Fatal(string(raw), err)
	}
}
