package core

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

type emptyRecommendationProvider struct{ responseCacheTestProvider }

func (*emptyRecommendationProvider) ValidRecommendation(string, json.RawMessage) error {
	return nil
}

func (*emptyRecommendationProvider) Recommendations(context.Context, string, json.RawMessage, []string) (RecommendationPage, error) {
	return RecommendationPage{HasMore: true}, nil
}

func TestNativeRecommendationsEmptyPageReleasesEngineLock(t *testing.T) {
	provider := &emptyRecommendationProvider{responseCacheTestProvider{descriptor: SourceDescriptor{ID: "empty-recommendations"}}}
	source := provider.Descriptor().ID
	Register(provider.Descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(source) })
	engine := &nativeEngine{downloader: &Downloader{}}
	input := nativeInput{Source: source, Category: "all"}
	if _, err := engine.nativeRecommendations(t.Context(), input); err == nil || !strings.Contains(err.Error(), "没有新的推荐") {
		t.Fatalf("空推荐页返回 %v", err)
	}
	cached := make(chan error, 1)
	go func() {
		_, err := engine.cachedRecommendations(source, input.Category)
		cached <- err
	}()
	select {
	case err := <-cached:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("空推荐页后读取缓存被锁阻塞")
	}
}
