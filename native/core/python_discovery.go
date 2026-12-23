package core

import (
	"context"
	"fmt"
	"time"
)

type pythonHome struct {
	Categories []Category `json:"categories"`
	Items      []Drama    `json:"items"`
}

func (engine *nativeEngine) pythonDiscoveryPage(ctx context.Context, p *jsProvider, page int, result *nativeCatalogResult) ([]Drama, bool, error) {
	source := p.module.manifest.ID
	if page > 1 {
		engine.mu.Lock()
		lead := engine.catalogStates[source].PythonLead
		engine.mu.Unlock()
		if lead != "" {
			return p.CatalogPage(ctx, page-1, lead)
		}
		return p.CatalogPage(ctx, page, "")
	}
	var home pythonHome
	if err := p.call(ctx, "discover", &home); err != nil {
		return nil, false, err
	}
	if ctx.Err() != nil {
		return nil, false, ctx.Err()
	}
	result.Categories = append([]Category{{Name: "全部"}}, home.Categories...)
	engine.rememberCategories(ctx, source, providerModuleVersion(p), result.Categories)
	if len(home.Items) > 0 {
		for i := range home.Items {
			validateSpiderCover(&home.Items[i])
		}
		if len(home.Categories) > 0 {
			result.pythonLead = home.Categories[0].ID
		}
		return home.Items, result.pythonLead != "", nil
	}
	return p.CatalogPage(ctx, 1, "")
}

type pythonDiscoveryKey struct{}

type pythonDiscoveryTiming struct {
	queue, compile, network time.Duration
	start, starting         time.Time
	startup                 time.Duration
	requestTimeout          time.Duration
	requests                int
}

func (timing *pythonDiscoveryTiming) finishStartup() {
	if !timing.starting.IsZero() {
		timing.startup += time.Since(timing.starting)
		timing.starting = time.Time{}
	}
}

func (d *Downloader) startPythonDiscovery(ctx context.Context, force bool) (context.Context, func()) {
	start := time.Now()
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	log := d.diagnostics != nil && d.incognitoMode() == "off" && (mode == "" || mode == "off")
	timeout, requestTimeout := 35*time.Second, 8*time.Second
	if force {
		timeout, requestTimeout = 45*time.Second, 12*time.Second
	}
	timing := &pythonDiscoveryTiming{start: start, requestTimeout: requestTimeout}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	return context.WithValue(ctx, pythonDiscoveryKey{}, timing), func() {
		cancel()
		elapsed := time.Since(start)
		if !log || elapsed < 2*time.Second || d.incognitoMode() != "off" {
			return
		}
		d.recordDiagnostic(diagnosticEvent{
			Level: "info", Event: "python_discovery_slow",
			Message: fmt.Sprintf("total=%dms queue=%dms compile=%dms startup=%dms network=%dms requests=%d",
				elapsed.Milliseconds(), timing.queue.Milliseconds(), timing.compile.Milliseconds(),
				timing.startup.Milliseconds(), timing.network.Milliseconds(), timing.requests),
		})
	}
}
