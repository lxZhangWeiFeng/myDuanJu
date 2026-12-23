//go:build !ios

package core

import (
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"
)

func BenchmarkPythonImportBatch(b *testing.B) {
	for b.Loop() {
		e := pythonTestEngine(b)
		if !e.downloader.pythonInstalled() {
			b.Fatal("运行包未通过校验")
		}
		measure := func(name string, n int, sample func(int) string) {
			b.Helper()
			times := make([]time.Duration, n)
			for i := range times {
				script := []byte(sample(i))
				start := time.Now()
				info, err := e.stagePythonScript(b.Context(), script, "example", nil)
				if err != nil || info.PythonCheck == nil || !info.PythonCheck.InventoryReady {
					b.Fatal(name, err)
				}
				if err := e.discardModulePackages([]string{info.Token}); err != nil {
					b.Fatal(err)
				}
				times[i] = time.Since(start)
			}
			slices.Sort(times)
			b.Logf("%s n=%d median=%s range=%s - %s", name, n, times[n/2], times[0], times[n-1])
		}
		fallback := func(i int) string {
			return testPythonSpider + fmt.Sprintf("    def other(self, item):\n        match item:\n            case %d: return True\n", i)
		}
		measure("static", 31, func(i int) string { return testPythonSpider + fmt.Sprintf("#%d", i) })
		measure("large repeat", 15, func(int) string { return strings.Repeat(testPythonSpider, 50) })
		measure("cold fallback", 1, func(int) string { return fallback(999) })
		measure("distinct fallback", 7, fallback)
		measure("repeated fallback", 5, func(int) string { return fallback(2) })
		measure("walrus", 5, func(i int) string {
			return testPythonSpider + fmt.Sprintf("    def getName(self): return (name := 'fixture%d')\n", i)
		})
		e.downloader.python.close()
	}
}
